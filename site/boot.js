// Runs before every other script on the page, so that no other script sees a sign-in code.
document.documentElement.classList.add('js');
(() => {
  const answer = new URLSearchParams(location.search);
  if (!answer.has('state') || !(answer.has('code') || answer.has('error'))) return;
  // In the small sign-in window: hand the answer to the page that opened it, which closes this window.
  // The code is worthless without the verifier, and that never leaves the memory of the other page.
  try {
    if (window.opener && !sessionStorage.getItem('bzops.pending')) {
      new BroadcastChannel('bzops.sign-in').postMessage({ answer: location.search });
      // If nobody waits for it any more, hub.js says that the sign-in did not finish.
      const root = document.documentElement;
      root.style.visibility = 'hidden';
      setTimeout(() => { root.style.visibility = ''; }, 2000);
    }
  } catch { /* an ordinary sign-in */ }
  let page = '/';
  try {
    sessionStorage.setItem('bzops.answer', location.search);
    page = JSON.parse(sessionStorage.getItem('bzops.pending')).page;
  } catch { /* hub.js reports the unfinished sign-in */ }
  history.replaceState(null, '', '/');
  // The provider knows one address. Go back to the language and page where the person started.
  if (!/^\/([A-Za-z-]+\/)?(#[a-z]+)?$/.test(page)) return;
  if (page.split('#')[0] === '/') history.replaceState(null, '', page);
  else location.replace(page);
})();
