const {writeFileSync} = require('node:fs')
const n = 130
let rings = ''
for (let i=0;i<n;i++) {
 const a = 2*Math.PI*i/n, s = Math.sin, c=Math.cos
 const r=214+10*c(3*a), h=106+10*s(3*a), w=62+6*c(2*a)
 const twist=0.57+0.71*s(3*a)+0.14*c(2*a)
 const alpha=0.18+0.35*(.5+.5*s(3*a+1.1))
 rings+='<ellipse transform="rotate('+(360*i/n).toFixed(3)+') translate('+r.toFixed(2)+' 0) rotate('+(twist*180/Math.PI).toFixed(2)+')" rx="'+w.toFixed(2)+'" ry="'+h.toFixed(2)+'" opacity="'+alpha.toFixed(3)+'"/>\n'
}
writeFileSync("public/orbit.svg",'<svg xmlns="http://www.w3.org/2000/svg" viewBox="-340 -340 680 680"><defs><linearGradient id="c" x2="1" y2=".8"><stop stop-color="#b12b19"/><stop offset=".65" stop-color="#ff5138"/><stop offset="1" stop-color="#ffad77"/></linearGradient></defs><g fill="none" stroke="url(#c)" stroke-width="1.15">'+rings+'</g></svg>')
