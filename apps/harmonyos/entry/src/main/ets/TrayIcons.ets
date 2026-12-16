import { image } from '@kit.ImageKit';
import { Context } from '@kit.AbilityKit';
import { statusBarManager } from '@kit.DeskTopExtensionKit';

export async function loadTrayIcons(context: Context): Promise<statusBarManager.StatusBarIcon> {
  const white = await loadTrayIcon(context, 'openvoice-tray-white.png');
  try {
    return {
      white,
      black: await loadTrayIcon(context, 'openvoice-tray-black.png')
    };
  } catch (error) {
    try {
      await white.release();
    } finally {
      throw new Error(`Unable to load tray icons: ${JSON.stringify(error)}`);
    }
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
