export interface InjectionStatus {
  result: number;
  status: number;
}

export const requestInjectionAuthorization: (callback: (status: number) => void) => number;
export const getInjectionStatus: () => InjectionStatus;
export const injectCtrlV: () => number;
