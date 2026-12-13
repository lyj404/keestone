import {fillLogin} from './page.js';
import {
  hostName, httpsOrigin, tokenPattern,
  type Account, type Failure, type PopupReply, type PopupRequest, type SiteTarget,
} from './protocol.js';

const storageKey = 'connectionToken';
const storageReady = chrome.storage.local.setAccessLevel({accessLevel: 'TRUSTED_CONTEXTS'});
const popupUrl = chrome.runtime.getURL('popup.html');

type NativeResponse = Record<string, unknown>;

async function native(method: string, params: Record<string, unknown> = {}): Promise<NativeResponse> {
  await storageReady;
  const stored = (await chrome.storage.local.get(storageKey))[storageKey];
  const token = typeof stored === 'string' && tokenPattern.test(stored) ? stored : undefined;
  try {
    const reply = await chrome.runtime.sendNativeMessage(hostName, {version: 1, method, token, ...params});
    if (!reply || typeof reply !== 'object' || Array.isArray(reply)) return {error: 'transportError'};
    return reply;
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    return {error: /specified native messaging host not found/i.test(message) ? 'hostMissing' : 'transportError'};
  }
}

function failure(reply: NativeResponse): Failure | undefined {
  return typeof reply.error === 'string' ? {error: reply.error} : undefined;
}

function isAccount(value: unknown): value is Account {
  if (!value || typeof value !== 'object') return false;
  const entry = value as Record<string, unknown>;
  return typeof entry.id === 'string' && typeof entry.title === 'string' &&
    typeof entry.username === 'string' && typeof entry.hasTotp === 'boolean';
}

async function captureTarget(): Promise<SiteTarget | Failure> {
  const [tab] = await chrome.tabs.query({active: true, currentWindow: true});
  if (tab?.id === undefined || !tab.url || tab.pendingUrl) return {error: 'unsupportedSite'};
  try {
    const origin = httpsOrigin(tab.url);
    if (!origin) return {error: 'unsupportedSite'};
    const [probe] = await chrome.scripting.executeScript({
      target: {tabId: tab.id, frameIds: [0]},
      func: () => window.top === window ? location.href : null,
    });
    if (!probe?.documentId || probe.result !== tab.url || probe.frameId !== 0) return {error: 'pageChanged'};
    return {tabId: tab.id, documentId: probe.documentId, href: tab.url, origin};
  } catch {
    return {error: 'unsupportedSite'};
  }
}

async function isActive(target: SiteTarget): Promise<boolean> {
  const [tab] = await chrome.tabs.query({active: true, currentWindow: true});
  return tab?.id === target.tabId && !tab.pendingUrl && tab.url === target.href && httpsOrigin(tab.url) === target.origin;
}

async function isCurrentDocument(target: SiteTarget): Promise<boolean> {
  const current = await captureTarget();
  return !('error' in current) && current.tabId === target.tabId &&
    current.documentId === target.documentId && current.href === target.href;
}

async function runFill(target: SiteTarget, login?: {username: string; password: string}): Promise<{ok: true} | Failure> {
  if (!await isActive(target)) return {error: 'pageChanged'};
  try {
    const [execution] = await chrome.scripting.executeScript({
      target: {tabId: target.tabId, documentIds: [target.documentId]},
      func: fillLogin,
      args: login ? [target.href, login] : [target.href],
    });
    return execution?.frameId === 0 ? execution.result ?? {error: 'pageChanged'} : {error: 'pageChanged'};
  } catch {
    return {error: 'pageChanged'};
  }
}

async function load(): Promise<PopupReply> {
  const status = await native('status');
  const statusFailure = failure(status);
  if (statusFailure) return statusFailure;
  if (status.status === 'locked') return {status: 'locked'};
  if (status.status !== 'ready') return {error: 'transportError'};
  const target = await captureTarget();
  if ('error' in target) return {status: 'ready', siteError: target.error};
  if (!await isActive(target)) return {status: 'ready', siteError: 'pageChanged'};
  const reply = await native('listAccounts', {origin: target.origin});
  const listFailure = failure(reply);
  if (listFailure) return listFailure;
  if (!Array.isArray(reply.accounts) || !reply.accounts.every(isAccount) || typeof reply.session !== 'string') {
    return {error: 'transportError'};
  }
  return {status: 'ready', target, session: reply.session, accounts: reply.accounts, truncated: reply.truncated === true};
}

async function handle(request: PopupRequest): Promise<PopupReply> {
  switch (request.action) {
    case 'load':
      return load();
    case 'pair': {
      if (!tokenPattern.test(request.code)) return {error: 'invalidPairingCode'};
      const reply = await native('pair', {code: request.code});
      const error = failure(reply);
      if (error) return error;
      if (typeof reply.token !== 'string' || !tokenPattern.test(reply.token)) return {error: 'transportError'};
      await chrome.storage.local.set({[storageKey]: reply.token});
      return {ok: true};
    }
    case 'generate': {
      const reply = await native('generatePassword', {...request.options});
      return failure(reply) ?? (typeof reply.password === 'string' ? {password: reply.password} : {error: 'transportError'});
    }
    case 'fill':
    case 'totp': {
      const {target, id, session} = request;
      if (!await isActive(target)) return {error: 'pageChanged'};
      if (request.action === 'fill') {
        const probe = await runFill(target);
        if ('error' in probe) return probe;
      } else if (!await isCurrentDocument(target)) {
        return {error: 'pageChanged'};
      }
      const reply = await native(request.action === 'fill' ? 'getLogin' : 'getTotp', {origin: target.origin, id, session});
      const error = failure(reply);
      if (error) return error;
      if (request.action === 'fill') {
        if (typeof reply.username !== 'string' || typeof reply.password !== 'string') return {error: 'transportError'};
        return runFill(target, {username: reply.username, password: reply.password});
      }
      if (!await isCurrentDocument(target)) return {error: 'pageChanged'};
      return typeof reply.code === 'string' && typeof reply.expiresAt === 'number'
        ? {code: reply.code, expiresAt: reply.expiresAt}
        : {error: 'transportError'};
    }
  }
}

chrome.runtime.onMessage.addListener((request: PopupRequest, sender, respond) => {
  if (sender.id !== chrome.runtime.id || sender.url !== popupUrl || !request) return;
  void handle(request).then(respond, () => respond({error: 'internalError'}));
  return true;
});
