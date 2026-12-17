import { socket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Bytes, MsgType, RectInfo, VIEWER_DEFAULT_PORT } from './ViewerProtocol';

const TAG: string = 'ORViewer';

export class FrameServer {
  private static shared: FrameServer | undefined = undefined;
  private server: socket.TCPSocketServer | undefined = undefined;
  private conn: socket.TCPSocketConnection | undefined = undefined;
  private buf: Uint8Array = new Uint8Array(1 << 16);
  private head: number = 0;
  private tail: number = 0;
  private onFrame: (r: RectInfo, px: ArrayBuffer, offset: number) => void
      = (r: RectInfo, px: ArrayBuffer, offset: number) => {};
  private onBatch: (count: number) => void = (count: number) => {};
  private onLinkUp: () => void = () => {};
  private onLinkDown: () => void = () => {};
  private running: boolean = false;

  static instance(): FrameServer {
    if (FrameServer.shared === undefined) {
      FrameServer.shared = new FrameServer();
    }
    return FrameServer.shared;
  }

  setHandlers(onFrame: (r: RectInfo, px: ArrayBuffer, offset: number) => void,
    onBatch: (count: number) => void, onLinkUp: () => void,
    onLinkDown: () => void): void {
    this.onFrame = onFrame;
    this.onBatch = onBatch;
    this.onLinkUp = onLinkUp;
    this.onLinkDown = onLinkDown;
  }

  isConnected(): boolean {
    return this.conn !== undefined;
  }

  start(port: number): Promise<void> {
    if (this.running) {
      return Promise.resolve();
    }
    const srv: socket.TCPSocketServer = socket.constructTCPSocketServerInstance();
    const addr: socket.NetAddress = { address: '127.0.0.1', port: port, family: 1 };
    this.server = srv;
    this.running = true;
    srv.on('connect', (c: socket.TCPSocketConnection) => {
      this.attach(c);
    });
    srv.on('error', (e: BusinessError) => {
      hilog.error(0x0000, TAG, 'server error %{public}d %{public}s', e.code, e.message);
    });
    return srv.listen(addr);
  }

  private attach(c: socket.TCPSocketConnection): void {
    const old: socket.TCPSocketConnection | undefined = this.conn;
    if (old !== undefined && old !== c) {
      old.close().then(() => {}).catch((e: BusinessError) => {
        hilog.warn(0x0000, TAG, 'old conn close %{public}d', e.code);
      });
    }
    this.conn = c;
    this.head = 0;
    this.tail = 0;
    c.on('message', (info: socket.SocketMessageInfo) => {
      this.onData(info.message);
    });
    c.on('close', () => {
      if (this.conn === c) {
        this.conn = undefined;
        this.head = 0;
        this.tail = 0;
        this.onLinkDown();
      }
    });
    c.on('error', (e: BusinessError) => {
      hilog.warn(0x0000, TAG, 'conn error %{public}d %{public}s', e.code, e.message);
    });
    this.onLinkUp();
  }

  private ensureCapacity(extra: number): void {
    const used: number = this.tail - this.head;
    if (this.tail + extra <= this.buf.byteLength) {
      return;
    }
    if (used + extra <= this.buf.byteLength) {
      this.buf.copyWithin(0, this.head, this.tail);
      this.head = 0;
      this.tail = used;
      return;
    }
    let cap: number = this.buf.byteLength * 2;
    const needed: number = used + extra;
    while (cap < needed) {
      cap = cap * 2;
    }
    const grown: Uint8Array = new Uint8Array(cap);
    grown.set(this.buf.subarray(this.head, this.tail), 0);
    this.buf = grown;
    this.head = 0;
    this.tail = used;
  }

  private onData(chunk: ArrayBuffer): void {
    const incoming: Uint8Array = new Uint8Array(chunk);
    this.ensureCapacity(incoming.byteLength);
    this.buf.set(incoming, this.tail);
    this.tail += incoming.byteLength;

    let frames: number = 0;
    while (this.tail - this.head >= 5) {
      const base: number = this.buf.byteOffset + this.head;
      const avail: number = this.tail - this.head;
      const dv: DataView = new DataView(this.buf.buffer, base, avail);
      const type: number = dv.getUint8(0);
      const len: number = dv.getUint32(1, true);
      if (avail < 5 + len) {
        break;
      }
      if (type === MsgType.FRAME && len >= 16) {
        const r: RectInfo = new RectInfo();
        r.fullW = dv.getUint32(5, true);
        r.fullH = dv.getUint32(9, true);
        r.x = dv.getUint16(13, true);
        r.y = dv.getUint16(15, true);
        r.w = dv.getUint16(17, true);
        r.h = dv.getUint16(19, true);
        const dataLen: number = len - 16;
        if (dataLen === r.w * r.h * 4 && dataLen > 0) {
          // Zero copy: hand the pixel bytes straight to the PixelMap writer.
          const pixels: ArrayBuffer = this.buf.buffer as ArrayBuffer;
          this.onFrame(r, pixels, base + 21 - this.buf.byteOffset);
          frames++;
        }
      } else if (type === MsgType.CLOSE) {
        this.disconnect();
        return;
      }
      this.head += 5 + len;
    }
    if (frames > 0) {
      this.onBatch(frames);
    }
    if (this.head > 0 && this.head === this.tail) {
      this.head = 0;
      this.tail = 0;
    } else if (this.head > (8 << 20)) {
      const used: number = this.tail - this.head;
      this.buf.copyWithin(0, this.head, this.tail);
      this.head = 0;
      this.tail = used;
    }
  }

  disconnect(): void {
    const c: socket.TCPSocketConnection | undefined = this.conn;
    this.conn = undefined;
    if (c !== undefined) {
      c.close().then(() => {}).catch((e: BusinessError) => {
        hilog.warn(0x0000, TAG, 'disconnect %{public}d', e.code);
      });
    }
  }

  private send(buf: ArrayBuffer): void {
    const c: socket.TCPSocketConnection | undefined = this.conn;
    if (c === undefined) {
      return;
    }
    const opts: socket.TCPSendOptions = { data: buf };
    c.send(opts).catch((e: BusinessError) => {
      hilog.warn(0x0000, TAG, 'send failed %{public}d %{public}s', e.code, e.message);
    });
  }

  sendHello(pxW: number, pxH: number, vpW: number, vpH: number): void {
    this.send(Bytes.hello(pxW, pxH, vpW, vpH));
  }

  sendMouseMove(xVp: number, yVp: number): void {
    this.send(Bytes.mouseMove(xVp, yVp));
  }

  sendMouseButton(button: number, pressed: boolean, xVp: number, yVp: number): void {
    this.send(Bytes.mouseButton(button, pressed, xVp, yVp));
  }

  sendWheel(dx: number, dy: number): void {
    this.send(Bytes.wheel(dx, dy));
  }

  sendGesture(phase: number, xVp: number, yVp: number, scale: number): void {
    this.send(Bytes.gesture(phase, xVp, yVp, scale));
  }

  sendKey(keyCode: number, pressed: boolean, mods: number, codepoint: number): void {
    this.send(Bytes.key(keyCode, pressed, mods, codepoint));
  }

  sendClose(): void {
    this.send(Bytes.close());
  }
}

export const DEFAULT_PORT: number = VIEWER_DEFAULT_PORT;
