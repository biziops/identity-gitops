(() => {
  const favicon = document.querySelector('link[rel="icon"]');
  const sync = () => {
    const mode = document.documentElement.dataset.theme === 'dark' ? 'dark' : 'light';
    favicon.href = 'https://brand-assets.re8ch.com/PRODUCTS/biziops/SVG/icon-' + mode + '.svg';
  };
  window.addEventListener('re8ch-theme-change', sync);
  sync();
  const panel = document.querySelector('aside[data-repo]');
  if (!panel) return;
  const get = selector => panel.querySelector(selector);
  const zh = document.documentElement.lang.startsWith('zh');
  const options = () => ({credentials:'omit', cache:'no-store', signal:AbortSignal.timeout(10000)});
  const day = 86400000;
  async function activity() {
    const today = Math.floor(Date.now()/day);
    const key='project-activity:'+panel.dataset.repo;
    try {
      const cached=JSON.parse(localStorage.getItem(key));
      if (cached?.end===today && cached.days?.length===14 && cached.days.every(n=>Number.isSafeInteger(n)&&n>=0)) {
        renderDays(cached.days,today,cached.more);
        if (Date.now()-cached.at<3600000) return;
      }
    } catch {}
    const since = new Date((today-13)*day).toISOString();
    const res = await fetch('https://api.github.com/repos/'+panel.dataset.repo+'/commits?per_page=100&since='+since,options());
    if (!res.ok) return;
    const commits = await res.json();
    const days = Array(14).fill(0);
    for (const {commit} of commits) {
      const index = 13-today+Math.floor(Date.parse(commit.committer.date)/day);
      if (index>=0 && index<14) days[index]++;
    }
    const more=res.headers.get('link')?.includes('rel="next"');
    try { localStorage.setItem(key,JSON.stringify({days,end:today,more,at:Date.now()})); } catch {}
    renderDays(days,today,more);
  }
  function renderDays(days,today,more) {
    const total = days.reduce((a,b)=>a+b,0);
    const count = total+(more?'+':'');
    const end = new Date(today*day).toISOString().slice(0,10);
    get('.activity').textContent = zh ? '截至 '+end+' 的 14 天 · '+count+' 次提交 ↗' : count+' commits · 14 days through '+end+' ↗';
    get('.bars').replaceChildren(...days.map((n,i)=>{
      const bar = document.createElement('i');
      bar.style.height = Math.max(4,100*n/Math.max(1,...days))+'%';
      bar.title = new Date((today-13+i)*day).toISOString().slice(0,10)+' UTC · '+n;
      if (!n) bar.style.opacity='.2';
      return bar;
    }));
  }

  async function report() {
    const reading=get('.reading'), trace=get('.trace');
    try {
      const response=await fetch('/customer-status/index.json',options());
      if (!response.ok) throw Error();
      const data=await response.json();

      const rows=data.receipts.filter(r=>r.customer==='re8ch');
      const n=rows.filter(r=>r.health==='healthy').length;
      const label=zh ? n+' / '+rows.length+' 份回执记录健康 · 非实时状态'
        : n+' of '+rows.length+' healthy at observation · historical';

      if (!rows.length) throw Error();
      reading.textContent=label+' ↗';
      trace.replaceChildren(...[n,rows.length-n].map((count,i)=>{
        const segment=document.createElement('i');
        segment.style.flexGrow=count;
        segment.hidden=!count;
        if (i) segment.className='other';
        return segment;
      }));
    } catch {
      trace.replaceChildren();
      reading.textContent=zh?'暂无报告 ↗':'Report unavailable ↗';
    }
  }
  activity().catch(()=>{});
  report();
  setInterval(()=>{ if (!document.hidden) report(); },300000);
})();
