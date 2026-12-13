// Chromium serializes this function for execution in the isolated world. Keep
// its helpers inside the function so it can run without access to this module.
export function fillLogin(
  expectedHref: string,
  credentials?: {username: string; password: string},
): {ok: true} | {error: string} {
  if (window.top !== window || location.href !== expectedHref || location.protocol !== 'https:') {
    return {error: 'pageChanged'};
  }

  const visible = (element: HTMLInputElement) => {
    const style = getComputedStyle(element);
    return element.getClientRects().length > 0 && style.visibility === 'visible' &&
      !element.matches(':disabled, [readonly]') &&
      !element.closest('[inert], [hidden], [aria-hidden="true"]');
  };
  const autocomplete = (input: HTMLInputElement) => (input.autocomplete || '').toLowerCase().split(/\s+/);
  const sameOriginAction = (action: string | null) => {
    try {
      const url = new URL(action || location.href, document.baseURI);
      return url.origin === location.origin && !url.username && !url.password;
    } catch {
      return false;
    }
  };
  const acceptsLogin = (form: HTMLFormElement) => {
    if (!sameOriginAction(form.getAttribute('action')) ||
        form.method !== 'post') {
      return false;
    }
    // Form controls can be associated using a form attribute, including
    // submit controls that live outside the form subtree.
    const submitters = Array.from(document.querySelectorAll('button, input')).filter(
      (element): element is HTMLButtonElement | HTMLInputElement =>
        (element instanceof HTMLButtonElement || element instanceof HTMLInputElement) &&
        element.form === form && (element.type === 'submit' || element.type === 'image'),
    );
    return submitters.every(
      (button) => (!button.hasAttribute('formaction') || sameOriginAction(button.getAttribute('formaction'))) &&
        (!button.hasAttribute('formmethod') || button.formMethod.toLowerCase() === 'post'),
    );
  };

  const candidates = [];
  for (const form of document.forms) {
    const inputs = Array.from(form.elements).filter(
      (element): element is HTMLInputElement => element instanceof HTMLInputElement && element.form === form,
    );
    const passwords = inputs.filter((input) => input.type === 'password' && visible(input));
    if (passwords.length !== 1 || autocomplete(passwords[0]).includes('new-password')) continue;
    const password = passwords[0];
    const text = inputs.filter((input) =>
      ['text', 'email', 'tel'].includes(input.type) && visible(input) &&
      !autocomplete(input).some((value) => ['one-time-code', 'new-password', 'cc-number'].includes(value)),
    );
    const marked = text.filter((input) => autocomplete(input).includes('username'));
    const usernames = marked.length > 0 ? marked : text.filter((input) =>
      Boolean(input.compareDocumentPosition(password) & Node.DOCUMENT_POSITION_FOLLOWING),
    );
    candidates.push({form, password, usernames});
  }
  if (candidates.length !== 1 || candidates[0].usernames.length > 1) return {error: 'ambiguousForm'};
  const {form, password, usernames: [username]} = candidates[0];
  if (!acceptsLogin(form)) return {error: 'unsafeForm'};
  if (!credentials) return {ok: true};

  const setValue = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set;
  if (!setValue) return {error: 'ambiguousForm'};
  const fields: [HTMLInputElement, string][] = [[password, credentials.password]];
  if (username && credentials.username) fields.unshift([username, credentials.username]);
  for (const [input, value] of fields) setValue.call(input, value);
  for (const [input] of fields) {
    input.dispatchEvent(new Event('input', {bubbles: true, composed: true}));
    input.dispatchEvent(new Event('change', {bubbles: true}));
  }
  return {ok: true};
}
