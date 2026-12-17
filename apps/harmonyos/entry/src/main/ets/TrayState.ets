import { BusinessError } from '@kit.BasicServicesKit';

export function describeTrayError(error: Error): string {
  const code = (error as BusinessError).code;
  const message = error.message ?? String(error);
  return code === undefined ? message : `${message} (code ${code})`;
}

export class TrayState {
  registered: boolean = false;
}

export const trayState: TrayState = new TrayState();
