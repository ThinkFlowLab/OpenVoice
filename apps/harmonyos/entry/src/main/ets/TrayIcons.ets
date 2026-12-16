import { image } from '@kit.ImageKit';
import { Context } from '@kit.AbilityKit';
import { statusBarManager } from '@kit.DeskTopExtensionKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describeTrayError } from './TrayState';

export async function releaseTrayIcons(icons: image.PixelMap[]): Promise<void> {
  const results = await Promise.allSettled(icons.map(async (icon) => icon.release()));
  results.forEach((result) => {
    if (result.status === 'rejected') {
      hilog.error(0, 'OpenVoice', 'Tray icon release failed: %{public}s', describeTrayError(result.reason as Error));
    }
  });
}

export async function loadTrayIcons(context: Context): Promise<statusBarManager.StatusBarIcon> {
  const white = await loadTrayIcon(context, 'openvoice-tray-white.png');
  try {
    return {
      white,
      black: await loadTrayIcon(context, 'openvoice-tray-black.png')
    };
  } catch (error) {
    await releaseTrayIcons([white]);
    throw new Error(`Unable to load tray icons: ${describeTrayError(error as Error)}`);
  }
}

async function loadTrayIcon(context: Context, path: string): Promise<image.PixelMap> {
  const rawFile = await context.resourceManager.getRawFd(path);
  try {
    const source = image.createImageSource(rawFile);
    try {
      return await source.createPixelMap({ desiredSize: { width: 24, height: 24 } });
    } finally {
      await source.release();
    }
  } finally {
    await context.resourceManager.closeRawFd(path);
  }
}
