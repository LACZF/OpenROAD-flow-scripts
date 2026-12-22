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
    hilog.info(DOMAIN, TAG, 'onCreate port=%{public}d density=%{public}s',
      port, density.toString());
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    const mainWindow: window.Window = windowStage.getMainWindowSync();

    // A normal, decorated window on purpose.  The top few vp of a full-screen
    // window belong to the system (drag/resize gesture), so a Qt menu bar
    // pinned to the top edge could not be clicked and pulled up the window
    // frame instead.  The title bar also gives the window somewhere to be
    // dragged and closed from, and keeps the menu bar clear of the edge.
    mainWindow.setWindowLayoutFullScreen(false).catch((err: BusinessError) => {
      hilog.warn(DOMAIN, TAG, 'setWindowLayoutFullScreen %{public}d', err.code);
    });
    mainWindow.setWindowKeepScreenOn(true).catch((err: BusinessError) => {
      hilog.warn(DOMAIN, TAG, 'setWindowKeepScreenOn %{public}d', err.code);
    });
    try {
      mainWindow.setWindowDecorVisible(true);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'setWindowDecorVisible %{public}d', e.code);
    }
    // The title bar is what makes a windowed GUI usable, but once the window
    // fills the screen it is only wasted space: drop it when maximized and put
    // it back when the window is restored.  The layout stays out of the system
    // areas, so the menu bar keeps clear of the top edge gesture zone.
    mainWindow.on('windowStatusChange', (status: window.WindowStatusType) => {
      const maximized: boolean = status === window.WindowStatusType.MAXIMIZE
        || status === window.WindowStatusType.FULL_SCREEN;
      try {
        mainWindow.setWindowDecorVisible(!maximized);
      } catch (err) {
        const e: BusinessError = err as BusinessError;
        hilog.warn(DOMAIN, TAG, 'windowStatusChange decor %{public}d', e.code);
      }
      hilog.info(DOMAIN, TAG, 'windowStatusChange %{public}d decor=%{public}s',
        status, (!maximized).toString());
    });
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
