import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window, display } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { VIEWER_DEFAULT_PORT } from '../common/ViewerProtocol';

const DOMAIN = 0x0000;
const TAG = 'ORViewer';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.error(DOMAIN, TAG, 'setColorMode failed %{public}d', e.code);
    }
    let port: number = VIEWER_DEFAULT_PORT;
    const params: Record<string, Object> | undefined = want.parameters;
    if (params !== undefined) {
      const raw: Object | undefined = params['port'];
      if (typeof raw === 'number') {
        port = raw;
      } else if (typeof raw === 'string') {
        const n: number = Number.parseInt(raw, 10);
        if (!Number.isNaN(n) && n > 0 && n < 65536) {
          port = n;
        }
      }
    }
    AppStorage.setOrCreate('viewerPort', port);
    // Render at the device's physical resolution only when asked: it
    // quadruples the pixel traffic on a 2x display, which makes the GUI feel
    // unresponsive.  Logical (vp) resolution is the default.
    let nativePixels: boolean = false;
    if (params !== undefined) {
      const raw: Object | undefined = params['px'];
      if (typeof raw === 'number') {
        nativePixels = raw !== 0;
      } else if (typeof raw === 'string') {
        nativePixels = raw !== '' && raw !== '0';
      }
    }
    AppStorage.setOrCreate('nativePixels', nativePixels);
    // --ps debug 1 shows an on-screen HUD with the input the viewer receives.
    let viewerDebug: boolean = false;
    if (params !== undefined) {
      const rawDebug: Object | undefined = params['debug'];
      if (typeof rawDebug === 'number') {
        viewerDebug = rawDebug !== 0;
      } else if (typeof rawDebug === 'string') {
        viewerDebug = rawDebug !== '' && rawDebug !== '0';
      }
    }
    AppStorage.setOrCreate('viewerDebug', viewerDebug);
    let density: number = 1;
    try {
      density = display.getDefaultDisplaySync().densityPixels;
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.error(DOMAIN, TAG, 'getDefaultDisplaySync failed %{public}d', e.code);
    }
    AppStorage.setOrCreate('density', density);
    hilog.info(DOMAIN, TAG, 'onCreate port=%{public}d density=%{public}f nativePixels=%{public}s',
      port, density, nativePixels.toString());
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    const mainWindow: window.Window = windowStage.getMainWindowSync();

    mainWindow.setWindowLayoutFullScreen(true).catch((err: BusinessError) => {
      hilog.warn(DOMAIN, TAG, 'setWindowLayoutFullScreen %{public}d', err.code);
    });
    mainWindow.setWindowKeepScreenOn(true).catch((err: BusinessError) => {
      hilog.warn(DOMAIN, TAG, 'setWindowKeepScreenOn %{public}d', err.code);
    });
    // The window opens at its default size otherwise, and the GUI is laid out
    // for that smaller frame.
    try {
      mainWindow.maximize();
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'maximize %{public}d', e.code);
    }
    try {
      mainWindow.setWindowDecorVisible(false);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'setWindowDecorVisible %{public}d', e.code);
    }
    try {
      mainWindow.setWindowTitle('OpenROAD');
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'setWindowTitle %{public}d', e.code);
    }

    const props: window.WindowProperties = mainWindow.getWindowProperties();
    AppStorage.setOrCreate('winW', props.windowRect.width);
    AppStorage.setOrCreate('winH', props.windowRect.height);

    mainWindow.on('windowSizeChange', (size: window.Size) => {
      AppStorage.setOrCreate('winW', size.width);
      AppStorage.setOrCreate('winH', size.height);
      hilog.info(DOMAIN, TAG, 'windowSizeChange %{public}d x %{public}d', size.width, size.height);
    });

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, 'content loaded');
    });
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, 'onForeground');
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, 'onBackground');
  }
}
