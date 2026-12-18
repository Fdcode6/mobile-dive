const pw = require('playwright')
;(async()=>{
 const b=await pw.chromium.launch()
 const page=await b.newPage({viewport:{width:1200,height:630},reducedMotion:'reduce'})
 await page.goto('http://127.0.0.1:8878/')
 await page.addStyleTag({content:`
.page {height:100vh;display:block;min-height:0}
header{position:absolute;left:7.1%;top:16%;padding:0}
header .brand{font-size:32px;gap:10px;letter-spacing:-.047em}
header .brand img{width:44px}
footer, .how, .signup, .copy>p{display:none}
main{display:block;padding:0}
.copy{position:absolute;left:7.1%;width:55%;top:31.5%}
.copy .ts-title{font-size:7.65vw;line-height:1.024;letter-spacing:-.041em;font-weight:524}
.tag{font-size:2.3vw;color:#d4caca;font-weight:460;letter-spacing:-.017em;margin-top:26px}
.flight{width:49%;top:50%;left:75.5%}
`})
 await page.evaluate(async()=>{
  const tagline=document.createElement('div');tagline.className='tag';tagline.textContent='Voice control with Skydive on your Mac.'
  document.querySelector('.copy').append(tagline)
  await document.fonts.ready
  await document.querySelector('.display').decode()
  await document.querySelector('.orbit').decode()
 })
 await page.screenshot({type:'jpeg',quality:95,path:'public/share.jpg'})
 await page.setViewportSize({width:1200,height:600})
 await page.screenshot({type:'jpeg',quality:95,path:'public/share-x.jpg'})
 await b.close()
})().catch(error=>{console.error(error);process.exitCode=1})
