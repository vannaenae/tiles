// The layout maths, the same as the app's (Sources/TilesCore/Layout.swift and Scrolling.swift).
// Used by the playground (layouts.js) and the features page (features.js).
const cols=(r,n,g)=>{let u=r.w-g*(n-1),o=[],c=r.x;for(let i=0;i<n;i++){let e=r.x+Math.round(u*(i+1)/n)+g*i;o.push({x:c,y:r.y,w:e-c,h:r.h});c=e+g}return o};
const rows=(r,n,g)=>{let u=r.h-g*(n-1),o=[],c=r.y;for(let i=0;i<n;i++){let e=r.y+Math.round(u*(i+1)/n)+g*i;o.push({x:r.x,y:c,w:r.w,h:e-c});c=e+g}return o};
const sc=(r,t,g)=>{let u=r.w-g,l=Math.round(u*t);return[{x:r.x,y:r.y,w:l,h:r.h},{x:r.x+l+g,y:r.y,w:u-l,h:r.h}]};
const sr=(r,t,g)=>{let u=r.h-g,l=Math.round(u*t);return[{x:r.x,y:r.y,w:r.w,h:l},{x:r.x,y:r.y+l+g,w:r.w,h:u-l}]};
// Like the app: a screen holds only as many tiles as fit (4 on a laptop), further windows share the
// last one, and no tile is wider than 2600 points.
function frames(kind,n,W,H){const g=Math.round(W/180),w=W-2*g,h=H-2*g;
 if(kind=='scrolling')return tiles(kind,n,W,H);
 const room=kind=='monocle'?n:Math.min(n,Math.max(4,Math.max(2,Math.floor(w/600))*Math.max(1,Math.floor(h/420))));
 const o=tiles(kind,room,W,H).map(r=>r.w>2600?{...r,x:r.x+(r.w-2600)/2,w:2600}:r);
 return[...o,...Array(n-room).fill(o[room-1])]}
function tiles(kind,n,W,H){const g=Math.round(W/180),a={x:g,y:g,w:W-2*g,h:H-2*g},t=.55;
 if(n==1&&a.w/a.h>=2&&kind!='monocle'){const w=Math.min(Math.round(a.w*.6),2600);return[{x:a.x+(a.w-w)/2,y:a.y,w,h:a.h}]}
 switch(kind){
 case'dwindle':{let o=[],rem=a;for(let i=0;i<n;i++){if(i==n-1){o.push(rem);break}let[p,q]=rem.w>=rem.h?sc(rem,i?.5:t,g):sr(rem,i?.5:t,g);o.push(p);rem=q}return o}
 case'master':{if(n<2)return[a];let[l,r]=sc(a,t,g);return[l,...rows(r,n-1,g)]}
 case'centered':{if(n<2)return[a];if(n==2)return sc(a,t,g);let mw=Math.round((a.w-2*g)*t),sw=Math.round((a.w-2*g-mw)/2),L={x:a.x,y:a.y,w:sw,h:a.h},M={x:L.x+sw+g,y:a.y,w:mw,h:a.h},R={x:M.x+mw+g,y:a.y,w:a.x+a.w-M.x-mw-g,h:a.h},s=n-1,rr=rows(R,Math.ceil(s/2),g),ll=rows(L,Math.floor(s/2),g),o=[M];for(let i=0;i<s;i++)o.push(i%2?ll[i>>1]:rr[i>>1]);return o}
 case'columns':return cols(a,n,g);
 case'thirds':{if(n<2)return[a];if(n==2)return sc(a,2/3,g);let c=cols(a,3,g);return[c[0],c[1],...rows(c[2],n-2,g)]}
 case'grid':{let s=Math.ceil(Math.sqrt(n)),rc=a.w>=a.h?Math.ceil(n/s):s,o=[],rem=n;rows(a,rc,g).forEach((r,i)=>{let k=Math.ceil(rem/(rc-i));o.push(...cols(r,k,g));rem-=k});return o}
 case'scrolling':{let w=Math.round(.5*(a.w+g)-g);return Array.from({length:n},(_,i)=>({x:a.x+i*(w+g),y:a.y,w,h:a.h}))}
 case'monocle':return Array(n).fill(a);}}
