// Roundtable app icon (variant O): four hand-stroked chalk quads on navy, coral lead set out.
// Usage: node make_icon.js > AppIcon.svg   (the full drawing reads fine down to 16 px)
function rng(s){return function(){s|=0;s=s+0x6D2B79F5|0;let t=Math.imul(s^s>>>15,1|s);t=t+Math.imul(t^t>>>7,61|t)^t;return((t^t>>>14)>>>0)/4294967296}}
const R = rng(37), j = s => (R()-.5)*s;
const pt = (r,a) => { a*=Math.PI/180; return (r*Math.cos(a)).toFixed(2)+" "+(r*Math.sin(a)).toFixed(2); };
const path = (d,col,w,op) => `<path d="${d}" fill="none" stroke="${col}" stroke-width="${w}" stroke-opacity="${op}" stroke-linecap="round" stroke-linejoin="round"/>`;
const cols = ["#E9E4D8","#E9E4D8","#E9E4D8","#EE9478"], ops = [.9,.65,.42,1];
let body = "";
for (let q=0;q<4;q++){
  const lead = q===3, col = cols[q], a0 = q*90+7, a1 = q*90+83;
  let g = "";
  const fw = 5, lw = 2, n = 24;
  let d=""; for(let i=0;i<=n;i++){const a=a0+(a1-a0)*i/n+j(2.5);const r=i%2?70+j(5):50+j(5);d+=(i?" L":"M")+pt(r,a)}
  g += path(d,col,fw,.72);
  d=""; for(let i=0;i<=n;i++){const a=a0+(a1-a0)*(i+.5)/n+j(3);const r=i%2?52+j(5):68+j(5);d+=(i?" L":"M")+pt(r,a)}
  g += path(d,col,fw*.7,.5);
  for (const r0 of [55,61,66]) { let s=""; for(let i=0;i<=10;i++){const a=a0+2+(a1-a0-4)*i/10;s+=(i?" L":"M")+pt(r0+j(3),a)} g += path(s,col,lw*1.6,.45); }
  for (let k=0;k<2;k++){
    let s=""; for(let i=0;i<=12;i++) s+=(i?" L":"M")+pt(72+j(2.5),a0-1+(a1-a0+2)*i/12+j(1)); g += path(s,col,lw,.9);
    s=""; for(let i=0;i<=12;i++) s+=(i?" L":"M")+pt(48+j(2.5),a0-1+(a1-a0+2)*i/12+j(1)); g += path(s,col,lw,.9);
    g += path("M"+pt(46+j(2),a0+j(2))+" L"+pt(74+j(2),a0+j(2)),col,lw,.9);
    g += path("M"+pt(46+j(2),a1+j(2))+" L"+pt(74+j(2),a1+j(2)),col,lw,.9);
  }
  const attrs = (lead ? ` transform="translate(9,-9)"` : "") + (ops[q] < 1 ? ` opacity="${ops[q]}"` : "") + ` filter="url(#rf)"`;
  body += `<g${attrs}>${g}</g>\n`;
}
// macOS grid: 824 px body on a 1024 canvas; the 180-unit mockup tile scales by 824/180.
const s = (824/180).toFixed(4);
process.stdout.write(`<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
<defs><filter id="rf" x="-15%" y="-15%" width="130%" height="130%"><feTurbulence type="fractalNoise" baseFrequency="0.035" numOctaves="2" seed="4" result="n"/><feDisplacementMap in="SourceGraphic" in2="n" scale="4" xChannelSelector="R" yChannelSelector="G"/></filter></defs>
<rect x="100" y="100" width="824" height="824" rx="185" fill="#1F2A44"/>
<g transform="translate(512 512) scale(${s})">
${body}</g>
</svg>
`);
