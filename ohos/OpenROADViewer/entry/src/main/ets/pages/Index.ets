import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { KeyCode } from '@kit.InputKit';
import { FrameServer } from '../common/FrameServer';
import { RectInfo, VIEWER_DEFAULT_PORT } from '../common/ViewerProtocol';

const TAG: string = 'ORViewer';
const TILE_PX: number = 512;
// Movement (in vp) that still counts as a tap.
const TAP_SLOP: number = 8;
// Movement under this is still a click: the release is delivered at the
// touch down point so it lands on the button that was pressed.
const TAP_SNAP: number = 24;
// Two fingers closer than this are one finger reported twice, not a pinch:
// a tap on a panel became a zoom because of it.
const PINCH_MIN_DIST: number = 24;

@Observed
class Tile {
  px: image.PixelMap | undefined = undefined;
  // CPU copy of the tile: Image does not redraw a PixelMap whose contents
  // changed in place, so a fresh PixelMap is built from this buffer.
  buf: Uint8Array | undefined = undefined;
  opts: image.InitializationOptions | undefined = undefined;
  version: number = 0;
  dirty: boolean = false;
  x: number = 0;
  y: number = 0;
  w: number = 0;
  h: number = 0;
}

@Component
struct TileView {
  @ObjectLink tile: Tile;
  @Prop density: number;

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.tile.px !== undefined) {
        Image(this.tile.px)
          .interpolation(ImageInterpolation.None)
          .objectFit(ImageFit.Fill)
          .width('100%')
          .height('100%')
        Text(this.tile.version.toString())
          .visibility(Visibility.None)
          .width(0)
          .height(0)
      }
    }
    .width(this.tile.w / this.density)
    .height(this.tile.h / this.density)
    .position({ x: this.tile.x / this.density, y: this.tile.y / this.density })
  }
}

@Entry
@Component
struct Index {
  @State status: string = 'Waiting for OpenROAD to connect on 127.0.0.1:' + VIEWER_DEFAULT_PORT;
  @State connected: boolean = false;
  @State tiles: Tile[] = [];
  @StorageLink('winW') @Watch('onWindowSize') winW: number = 0;
  @StorageLink('winH') @Watch('onWindowSize') winH: number = 0;
  @StorageLink('density') densityPx: number = 1;
  @StorageLink('nativePixels') nativePixels: boolean = false;
  @StorageLink('viewerPort') viewerPort: number = VIEWER_DEFAULT_PORT;
  @StorageLink('viewerDebug') viewerDebug: boolean = false;
  @State debugText: string = '';
  private server: FrameServer = FrameServer.instance();
  private fbW: number = 0;
  private fbH: number = 0;
  private renderTimerActive: boolean = false;
  private lastRenderMs: number = 0;
  private shiftDown: boolean = false;
  private ctrlDown: boolean = false;
  private altDown: boolean = false;
  private metaDown: boolean = false;
  private lastX: number = 0;
  private lastY: number = 0;
  private lastMoveMs: number = 0;
  // Two-finger pinch on the touchscreen: once a second finger lands, touch
  // events drive a zoom gesture instead of emulated mouse events until every
  // finger is up again.
  private pinchActive: boolean = false;
  private pinchLastDist: number = 0;
  private pinchX: number = 0;
  private pinchY: number = 0;
  // A tap that moves a few pixels must stay a tap: the layout would otherwise
  // pan (and a toolbar button would not be pressed and released in place).
  private touchDownX: number = 0;
  private touchDownY: number = 0;
  private touchMoved: boolean = false;
  private touchMaxDist: number = 0;
  private mouseButtonDown: boolean = false;
  // Touchpad pinch: getPinchAxisScaleValue() is the distance ratio since the
  // fingers touched, so the messages carry the ratio since the last event.
  private lastPinchScale: number = 0;

  private trace(line: string): void {
    if (!this.viewerDebug) {
      return;
    }
    this.debugText = line;
    hilog.info(0x0000, TAG, '%{public}s', line);
  }

  aboutToAppear(): void {
    hilog.info(0x0000, TAG, 'viewer up: pinch + tile repaint');
    this.server.setHandlers(
      (r: RectInfo, px: ArrayBuffer, offset: number) => {
        this.applyFrame(r, px, offset);
      },
      (count: number) => {
        this.requestRender();
      },
      () => {
        this.connected = true;
        this.status = 'Connected';
        this.sendHelloNow();
      },
      () => {
        this.connected = false;
        this.status = 'Disconnected, waiting for OpenROAD on 127.0.0.1:' + this.viewerPort;
      }
    );
    this.server.start(this.viewerPort).then(() => {
      hilog.info(0x0000, TAG, 'listening on %{public}d', this.viewerPort);
      this.status = 'Listening on 127.0.0.1:' + this.viewerPort;
    }).catch((e: BusinessError) => {
      hilog.error(0x0000, TAG, 'listen failed %{public}d %{public}s', e.code, e.message);
      this.status = 'Listen failed: ' + e.message;
    });
  }

  aboutToDisappear(): void {
    this.server.sendClose();
  }

  private vpW(): number {
    return this.densityPx > 0 ? Math.round(this.winW / this.densityPx) : this.winW;
  }

  private vpH(): number {
    return this.densityPx > 0 ? Math.round(this.winH / this.densityPx) : this.winH;
  }

  // Framebuffer pixels per vp: 1 when the GUI is rendered at logical
  // resolution (default, ~4x less pixel traffic on a 2x display), or the
  // device density when nativePixels is on.
  private fbDensity(): number {
    if (!this.nativePixels) {
      return 1;
    }
    return this.densityPx > 0 ? this.densityPx : 1;
  }

  private sendHelloNow(): void {
    const pxW: number = this.nativePixels ? this.winW : this.vpW();
    const pxH: number = this.nativePixels ? this.winH : this.vpH();
    this.server.sendHello(pxW, pxH, this.vpW(), this.vpH());
  }

  onWindowSize(): void {
    if (this.server.isConnected()) {
      this.sendHelloNow();
    }
  }

  private buildTiles(w: number, h: number): void {
    const next: Tile[] = [];
    for (let y = 0; y < h; y += TILE_PX) {
      for (let x = 0; x < w; x += TILE_PX) {
        const tw: number = Math.min(TILE_PX, w - x);
        const th: number = Math.min(TILE_PX, h - y);
        const opts: image.InitializationOptions = {
          size: { width: tw, height: th },
          srcPixelFormat: image.PixelMapFormat.BGRA_8888,
          pixelFormat: image.PixelMapFormat.BGRA_8888,
          editable: true
        };
        const tile: Tile = new Tile();
        tile.x = x;
        tile.y = y;
        tile.w = tw;
        tile.h = th;
        tile.buf = new Uint8Array(tw * th * 4);
        tile.opts = opts;
        try {
          tile.px = image.createPixelMapSync(tile.buf.buffer as ArrayBuffer, opts);
        } catch (e) {
          const err: BusinessError = e as BusinessError;
          hilog.error(0x0000, TAG, 'createPixelMap failed %{public}d %{public}s', err.code, err.message);
          tile.px = undefined;
        }
        next.push(tile);
      }
    }
    this.tiles = next;
    this.fbW = w;
    this.fbH = h;
    hilog.info(0x0000, TAG, 'tiles rebuilt for %{public}dx%{public}d (%{public}d tiles)', w, h,
      next.length);
  }

  private applyFrame(r: RectInfo, px: ArrayBuffer, offset: number): void {
    if (r.fullW <= 0 || r.fullH <= 0 || r.w <= 0 || r.h <= 0) {
      return;
    }
    if (this.fbW !== r.fullW || this.fbH !== r.fullH) {
      this.buildTiles(r.fullW, r.fullH);
    }
    const stride: number = r.w * 4;
    const src: Uint8Array = new Uint8Array(px, offset, r.w * r.h * 4);
    for (let i = 0; i < this.tiles.length; i++) {
      const tile: Tile = this.tiles[i];
      const buf: Uint8Array | undefined = tile.buf;
      if (buf === undefined) {
        continue;
      }
      const ix: number = Math.max(r.x, tile.x);
      const iy: number = Math.max(r.y, tile.y);
      const ex: number = Math.min(r.x + r.w, tile.x + tile.w);
      const ey: number = Math.min(r.y + r.h, tile.y + tile.h);
      if (ex <= ix || ey <= iy) {
        continue;
      }
      const rowBytes: number = (ex - ix) * 4;
      const srcX: number = (ix - r.x) * 4;
      const dstStride: number = tile.w * 4;
      const dstX: number = (ix - tile.x) * 4;
      for (let row = 0; row < ey - iy; row++) {
        const from: number = (iy - r.y + row) * stride + srcX;
        const to: number = (iy - tile.y + row) * dstStride + dstX;
        buf.set(src.subarray(from, from + rowBytes), to);
      }
      tile.dirty = true;
    }
  }

  private requestRender(): void {
    if (this.renderTimerActive) {
      return;
    }
    const now: number = Date.now();
    const delay: number = this.lastRenderMs + 16 > now ? this.lastRenderMs + 16 - now : 0;
    this.renderTimerActive = true;
    setTimeout(() => {
      this.renderTimerActive = false;
      this.lastRenderMs = Date.now();
      for (let i = 0; i < this.tiles.length; i++) {
        const tile: Tile = this.tiles[i];
        if (tile.dirty) {
          tile.dirty = false;
          if (tile.buf !== undefined && tile.opts !== undefined) {
            try {
              // Image does not repaint a PixelMap modified in place: replace it
              // with one built from the updated tile buffer.
              tile.px = image.createPixelMapSync(tile.buf.buffer as ArrayBuffer,
                tile.opts);
            } catch (e) {
              const err: BusinessError = e as BusinessError;
              hilog.error(0x0000, TAG, 'createPixelMap failed %{public}d %{public}s',
                err.code, err.message);
            }
          }
          tile.version = tile.version + 1;
        }
      }
    }, delay);
  }

  private modBits(): number {
    let m: number = 0;
    if (this.shiftDown) {
      m = m + 1;
    }
    if (this.ctrlDown) {
      m = m + 2;
    }
    if (this.altDown) {
      m = m + 4;
    }
    if (this.metaDown) {
      m = m + 8;
    }
    return m;
  }

  private isShiftCode(code: number): boolean {
    return code === KeyCode.KEYCODE_SHIFT_LEFT || code === KeyCode.KEYCODE_SHIFT_RIGHT;
  }

  private isCtrlCode(code: number): boolean {
    return code === KeyCode.KEYCODE_CTRL_LEFT || code === KeyCode.KEYCODE_CTRL_RIGHT;
  }

  private isAltCode(code: number): boolean {
    return code === KeyCode.KEYCODE_ALT_LEFT || code === KeyCode.KEYCODE_ALT_RIGHT;
  }

  private isMetaCode(code: number): boolean {
    return code === KeyCode.KEYCODE_META_LEFT || code === KeyCode.KEYCODE_META_RIGHT;
  }

  private handleKey(event: KeyEvent): void {
    const pressed: boolean = event.type === KeyType.Down;
    const code: number = event.keyCode;
    if (this.isShiftCode(code)) {
      this.shiftDown = pressed;
    } else if (this.isCtrlCode(code)) {
      this.ctrlDown = pressed;
    } else if (this.isAltCode(code)) {
      this.altDown = pressed;
    } else if (this.isMetaCode(code)) {
      this.metaDown = pressed;
    }
    let cp: number = 0;
    if (pressed && event.keyText !== undefined && event.keyText.length > 0) {
      cp = event.keyText.charCodeAt(0);
    }
    if (pressed) {
      this.trace('key code=' + code + ' text="' + (event.keyText ?? '') + '" cp=' + cp);
    }
    this.server.sendKey(code, pressed, this.modBits(), cp);
  }

  private handleMouse(event: MouseEvent): void {
    // Touch input is handled by handleTouch: ArkUI also synthesises mouse
    // events for it, and delivering both made every click arrive twice.
    if (event.source === SourceType.TouchScreen) {
      return;
    }
    this.trace('mouse action=' + event.action + ' ' + event.x + ',' + event.y);
    this.lastX = event.x;
    this.lastY = event.y;
    if (event.action === MouseAction.Move) {
      const now: number = Date.now();
      if (now - this.lastMoveMs < 16) {
        return;
      }
      this.lastMoveMs = now;
      this.server.sendMouseMove(event.x, event.y);
      return;
    }
    if (event.action === MouseAction.Press || event.action === MouseAction.Release) {
      let btn: number = 1;
      if (event.button === MouseButton.Right) {
        btn = 2;
      } else if (event.button === MouseButton.Middle) {
        btn = 3;
      }
      const pressed: boolean = event.action === MouseAction.Press;
      // Never send a release for a button openroad never saw pressed: that
      // crashed it, and a lost press is a click that does nothing.
      if (pressed === this.mouseButtonDown) {
        return;
      }
      this.mouseButtonDown = pressed;
      this.server.sendMouseButton(btn, pressed, event.x, event.y);
    }
  }

  private pinchDistance(touches: TouchObject[]): number {
    if (touches.length < 2) {
      return 0;
    }
    const dx: number = touches[0].x - touches[1].x;
    const dy: number = touches[0].y - touches[1].y;
    return Math.sqrt(dx * dx + dy * dy);
  }

  private liveTouches(touches: TouchObject[]): TouchObject[] {
    // Only fingers that are still down, counted once: a lifted or hover
    // pointer in the list turned a single-finger drag into a pinch.
    const out: TouchObject[] = [];
    for (const t of touches) {
      if (t.type === TouchType.Up || t.type === TouchType.Cancel) {
        continue;
      }
      let dup: boolean = false;
      for (const o of out) {
        if (o.id === t.id) {
          dup = true;
          break;
        }
      }
      if (!dup) {
        out.push(t);
      }
    }
    return out;
  }

  private handleTouch(event: TouchEvent): void {
    if (event.source === SourceType.Mouse) {
      return;
    }
    const touches: TouchObject[] = this.liveTouches(event.touches);
    this.trace('touch type=' + event.type + ' touches=' + touches.length
      + ' changed=' + event.changedTouches.length);
    if (this.pinchActive) {
      if (touches.length >= 2) {
        const dist: number = this.pinchDistance(touches);
        this.pinchX = (touches[0].x + touches[1].x) / 2;
        this.pinchY = (touches[0].y + touches[1].y) / 2;
        if (dist > 0 && this.pinchLastDist > 0) {
          const ratio: number = dist / this.pinchLastDist;
          if (Math.abs(ratio - 1) > 0.002) {
            this.server.sendGesture(1, this.pinchX, this.pinchY, ratio);
          }
        }
        this.pinchLastDist = dist;
        return;
      }
      // 'touches' can already be empty when the last finger lifts, so the end
      // of the gesture is driven by the event type as well.
      if (touches.length === 0 || event.type === TouchType.Up
          || event.type === TouchType.Cancel) {
        this.pinchActive = false;
        this.pinchLastDist = 0;
        this.server.sendGesture(2, this.pinchX, this.pinchY, 1);
        return;
      }
    }
    if (touches.length >= 2 && this.pinchDistance(touches) >= PINCH_MIN_DIST) {
      const dist: number = this.pinchDistance(touches);
      this.pinchX = (touches[0].x + touches[1].x) / 2;
      this.pinchY = (touches[0].y + touches[1].y) / 2;
      // A second finger landed: stop emulating a left-button drag.
      this.pinchActive = true;
      this.pinchLastDist = dist;
      this.trace('pinch begin dist=' + dist.toFixed(1));
      if (this.mouseButtonDown) {
        this.mouseButtonDown = false;
        this.server.sendMouseButton(1, false, this.pinchX, this.pinchY);
      }
      this.server.sendGesture(0, this.pinchX, this.pinchY, 1);
      return;
    }
    if (this.pinchActive) {
      // 'touches' can already be empty when the last finger lifts, so the end
      // of the gesture is driven by the event type as well.
      if (touches.length === 0 || event.type === TouchType.Up
          || event.type === TouchType.Cancel) {
        this.pinchActive = false;
        this.pinchLastDist = 0;
        this.server.sendGesture(2, this.pinchX, this.pinchY, 1);
      }
      return;
    }
    // A single finger drives the mouse.  The finger that triggered the event is
    // in changedTouches; 'touches' is empty on the last Up, and returning early
    // there would leave the emulated button pressed for good.
    let t: TouchObject | undefined = undefined;
    if (event.changedTouches.length > 0) {
      t = event.changedTouches[0];
    } else if (touches.length > 0) {
      t = touches[0];
    }
    if (t === undefined) {
      return;
    }
    if (event.type === TouchType.Down) {
      if (this.mouseButtonDown) {
        // The release of a previous press never arrived: close it, or every
        // later click is dropped as a second press.
        this.mouseButtonDown = false;
        this.server.sendMouseButton(1, false, this.touchDownX, this.touchDownY);
      }
      this.touchDownX = t.x;
      this.touchDownY = t.y;
      this.touchMoved = false;
      this.touchMaxDist = 0;
      this.mouseButtonDown = true;
      this.trace('down ' + t.x + ',' + t.y);
      this.server.sendMouseButton(1, true, t.x, t.y);
    } else if (event.type === TouchType.Move) {
      if (!this.mouseButtonDown) {
        return;
      }
      const mx: number = t.x - this.touchDownX;
      const my: number = t.y - this.touchDownY;
      const md: number = Math.sqrt(mx * mx + my * my);
      if (md > this.touchMaxDist) {
        this.touchMaxDist = md;
      }
      if (!this.touchMoved) {
        if (md < TAP_SLOP) {
          return;
        }
        this.touchMoved = true;
        this.trace('drag from ' + this.touchDownX + ',' + this.touchDownY);
      }
      this.server.sendMouseMove(t.x, t.y);
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (this.mouseButtonDown) {
        this.mouseButtonDown = false;
        // A short wobble must not turn a click into a drag that ends outside
        // the button: land the release where the finger went down.
        const isTap: boolean = this.touchMaxDist <= TAP_SNAP;
        const x: number = isTap ? this.touchDownX : t.x;
        const y: number = isTap ? this.touchDownY : t.y;
        if (isTap) {
          this.trace('tap ' + x + ',' + y + ' wobble=' + this.touchMaxDist.toFixed(1));
        }
        this.server.sendMouseButton(1, false, x, y);
      }
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      ForEach(this.tiles, (tile: Tile) => {
        TileView({ tile: tile, density: this.fbDensity() })
      }, (tile: Tile) => tile.x + '_' + tile.y + '_' + tile.w + '_' + tile.h)

      if (this.viewerDebug) {
        Text(this.debugText)
          .fontSize(12)
          .fontColor('#00FF00')
          .backgroundColor('#AA000000')
          .padding(4)
          .position({ x: 8, y: 8 })
          .maxLines(4)
      }

      if (!this.connected) {
        Text(this.status)
          .fontSize(14)
          .fontColor('#E0E0E0')
          .backgroundColor('#66000000')
          .padding(6)
          .margin(8)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
    .clip(true)
    .focusable(true)
    .defaultFocus(true)
    .focusOnTouch(true)
    .onMouse((event: MouseEvent) => {
      this.handleMouse(event);
    })
    .onTouch((event: TouchEvent) => {
      this.handleTouch(event);
    })
    .onAxisEvent((event: AxisEvent) => {
      // A touchpad pinch arrives as a pinch axis event; a two-finger scroll
      // arrives as scroll steps and is forwarded as a wheel.
      const pinch: number = event.getPinchAxisScaleValue();
      if (pinch > 0) {
        if (event.action === AxisAction.BEGIN || this.lastPinchScale <= 0) {
          this.lastPinchScale = pinch;
          this.server.sendGesture(0, event.x, event.y, 1);
          return;
        }
        if (event.action === AxisAction.END || event.action === AxisAction.CANCEL) {
          this.lastPinchScale = 0;
          this.server.sendGesture(2, event.x, event.y, 1);
          return;
        }
        const ratio: number = pinch / this.lastPinchScale;
        this.lastPinchScale = pinch;
        if (Math.abs(ratio - 1) > 0.002) {
          this.server.sendGesture(1, event.x, event.y, ratio);
        }
        return;
      }
      const s: number | undefined = event.scrollStep;
      if (s !== undefined && s !== 0) {
        this.server.sendWheel(0, s);
      }
    })
    .onKeyEvent((event: KeyEvent) => {
      this.handleKey(event);
    })
  }
}
