import type {LoadResult, PopupReply, PopupRequest} from './protocol.js';

const text = (key: string, substitutions?: string | string[]) =>
  chrome.i18n.getMessage(key, substitutions);
const element = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;
const status = element<HTMLParagraphElement>('status');
const feedback = element<HTMLParagraphElement>('feedback');
const pair = element<HTMLFormElement>('pair');
const logins = element<HTMLElement>('logins');
const accounts = element<HTMLUListElement>('accounts');
const generator = element<HTMLDetailsElement>('generator');
const pairCode = element<HTMLInputElement>('pair-code');
let busy = false;
let feedbackTimer: ReturnType<typeof setInterval> | undefined;

const retryErrors = new Set(['locked', 'unpaired', 'disabled', 'staleSession', 'entryUnavailable', 'desktopUnavailable', 'pageChanged']);

async function send(request: PopupRequest): Promise<PopupReply> {
  try {
    return await chrome.runtime.sendMessage(request) as PopupReply ?? {error: 'internalError'};
  } catch {
    return {error: 'internalError'};
  }
}

function showFeedback(message: string, expiresAt?: number) {
  clearInterval(feedbackTimer);
  feedback.hidden = !message;
  feedback.textContent = message;
  if (expiresAt === undefined) return;
  const update = () => {
    const remaining = Math.max(0, Math.ceil((expiresAt - Date.now()) / 1000));
    feedback.textContent = remaining > 0 ? text('totpCopied', String(remaining)) : text('totpExpired');
    if (remaining === 0) clearInterval(feedbackTimer);
  };
  feedbackTimer = setInterval(update, 250);
  update();
}

function errorText(error: string): string {
  return text(error) || text('internalError');
}

function showLoadError(error: string) {
  logins.hidden = true;
  accounts.replaceChildren();
  generator.hidden = true;
  pair.hidden = error !== 'unpaired';
  status.textContent = errorText(error);
}

function showVault(reply: LoadResult) {
  pair.hidden = true;
  generator.hidden = false;
  logins.hidden = !reply.target;
  accounts.replaceChildren();
  if (reply.status === 'locked') {
    status.textContent = text('locked');
    return;
  }
  if (reply.siteError || !reply.target || !reply.session) {
    status.textContent = errorText(reply.siteError ?? 'unsupportedSite');
    return;
  }
  const {target, session} = reply;
  const site = element<HTMLHeadingElement>('site');
  site.textContent = new URL(target.href).host;
  status.textContent = reply.truncated ? text('truncated') : reply.accounts?.length ? '' : text('noMatches');
  for (const account of reply.accounts ?? []) {
    const item = document.createElement('li');
    item.className = 'row';
    const label = document.createElement('div');
    label.className = 'account-label';
    const title = document.createElement('strong');
    title.textContent = account.title || account.username || text('untitledEntry');
    title.title = title.textContent;
    label.append(title);
    if (account.title && account.username) {
      const username = document.createElement('small');
      username.textContent = username.title = account.username;
      label.append(username);
    }
    item.append(label);
    if (account.hasTotp) {
      item.append(actionButton('copyTotp', () => copyTotp({action: 'totp', target, session, id: account.id})));
    }
    item.append(actionButton('fill', async () => {
      const result = await send({action: 'fill', target, session, id: account.id});
      if ('error' in result) await showActionError(result.error);
      else if ('ok' in result) showFeedback(text('filled'));
    }));
    accounts.append(item);
  }
}

function actionButton(key: string, action: () => Promise<void>) {
  const button = document.createElement('button');
  button.type = 'button';
  button.textContent = text(key);
  button.addEventListener('click', () => void run(action));
  return button;
}

async function refresh() {
  const reply = await send({action: 'load'});
  if ('error' in reply) showLoadError(reply.error);
  else if ('status' in reply) showVault(reply);
}

async function showActionError(error: string) {
  if (retryErrors.has(error)) await refresh();
  showFeedback(errorText(error));
}

async function copyTotp(request: PopupRequest) {
  const result = await send(request);
  if ('error' in result) {
    await showActionError(result.error);
  } else if ('code' in result) {
    if (result.expiresAt <= Date.now()) {
      showFeedback(text('totpExpired'));
      return;
    }
    await navigator.clipboard.writeText(result.code);
    showFeedback(text('copied'), result.expiresAt);
  }
}

async function run(action: () => Promise<void>) {
  if (busy) return;
  busy = true;
  showFeedback('');
  const buttons = Array.from(document.querySelectorAll('button'));
  buttons.forEach((button) => button.disabled = true);
  try {
    await action();
  } catch {
    showFeedback(text('actionFailed'));
  } finally {
    busy = false;
    buttons.forEach((button) => button.disabled = false);
  }
}

document.documentElement.lang = chrome.i18n.getUILanguage();
document.title = text('extensionName');
for (const node of document.querySelectorAll<HTMLElement>('[data-message]')) {
  node.textContent = text(node.dataset.message!);
}
element('refresh').addEventListener('click', () => void run(refresh));
pair.addEventListener('submit', (event) => {
  event.preventDefault();
  void run(async () => {
    const code = pairCode.value.trim();
    pairCode.value = '';
    const reply = await send({action: 'pair', code});
    if ('error' in reply) await showActionError(reply.error);
    else if ('ok' in reply) await refresh();
  });
});
element<HTMLFormElement>('generate').addEventListener('submit', (event) => {
  event.preventDefault();
  void run(async () => {
    const reply = await send({action: 'generate', options: {
      length: element<HTMLInputElement>('length').valueAsNumber,
      uppercase: element<HTMLInputElement>('uppercase').checked,
      lowercase: element<HTMLInputElement>('lowercase').checked,
      digits: element<HTMLInputElement>('digits').checked,
      symbols: element<HTMLInputElement>('symbols').checked,
    }});
    if ('error' in reply) await showActionError(reply.error);
    else if ('password' in reply) {
      await navigator.clipboard.writeText(reply.password);
      showFeedback(text('copied'));
    }
  });
});
status.textContent = text('connecting');
void run(refresh);
