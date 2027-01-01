// Runs before every other script on the page, so that no other script sees a sign-in code.
document.documentElement.classList.add('js');
(() => {
  const answer = new URLSearchParams(location.search);
  if (!answer.has('state') || !(answer.has('code') || answer.has('error'))) return;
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
