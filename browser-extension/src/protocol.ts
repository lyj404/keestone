export const hostName = 'com.keestone.browser';
export const tokenPattern = /^[A-Za-z0-9_-]{43}$/;

export interface SiteTarget {
  tabId: number;
  documentId: string;
  href: string;
  origin: string;
}

export interface Account {
  id: string;
  title: string;
  username: string;
  hasTotp: boolean;
}

export interface GeneratorOptions {
  length: number;
  uppercase: boolean;
  lowercase: boolean;
  digits: boolean;
  symbols: boolean;
}

export type PopupRequest =
  | {action: 'load'}
  | {action: 'pair'; code: string}
  | {action: 'generate'; options: GeneratorOptions}
  | {action: 'fill' | 'totp'; target: SiteTarget; session: string; id: string};

export type Failure = {error: string};
export type LoadResult = {
  status: 'ready' | 'locked';
  target?: SiteTarget;
  siteError?: string;
  session?: string;
  accounts?: Account[];
  truncated?: boolean;
};

type Success = LoadResult | {ok: true} | {password: string} | {code: string; expiresAt: number};
export type PopupReply = Success | Failure;

export function httpsOrigin(href: string): string | null {
  try {
    const url = new URL(href);
    if (url.protocol !== 'https:' || url.username || url.password || !url.hostname) {
      return null;
    }
    return `https://${url.hostname}:${url.port || '443'}`;
  } catch {
    return null;
  }
}
