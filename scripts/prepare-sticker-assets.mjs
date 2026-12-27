// Run from repository root with an npm dependency directory and a Fluent Emoji checkout.
// npm i sharp@0.35.6 @phosphor-icons/core@2.1.1 @phosphor-icons/web@2.1.2 fontkit@3.1.1
import fs from 'node:fs'
import path from 'node:path'
import {createRequire} from 'node:module'
const req=createRequire(path.resolve(process.argv[2],'package.json'))
const sharp=req('sharp'), {icons}=req('@phosphor-icons/core'), fontkit=req('fontkit')
const src=process.argv[2]+'/node_modules/', root='ios-app/App/Resources/Bundled/', dest=root+'stickers/'
const read=p=>fs.readFileSync(p,'utf8')
const write=(p,x)=>fs.writeFileSync(dest+p,JSON.stringify({version:1,items:x}))
for(const d of ['official','phosphor','fluent_smileys']) fs.mkdirSync(dest+d,{recursive:true})
if(!fs.existsSync(dest+'official/manifest.json')) write('official/manifest.json',[])
const tokens=[...new Set(icons.flatMap(i=>i.name.split('-')))].sort()
const dict={}
read('scripts/phosphor-zh.txt').trim().split(/\r?\n/).forEach((line,i)=>{
 const keys=tokens.filter(k=>k[0]===String.fromCharCode(97+i)), values=line.split(' ')
 if(keys.length!==values.length)throw Error(keys[0]+': '+keys.length+' vs '+values.length)
 keys.forEach((k,j)=>dict[k]=values[j])
})
const fonts=[]
const points=new Map()
let total=0
for(const w of ['regular','bold','fill','duotone']){
 const dir=src+'@phosphor-icons/web/src/'+w+'/', file=fs.readdirSync(dir).find(n=>n.endsWith('.ttf'))
 const font=fontkit.openSync(dir+file)
 // Core 2.1.1 has nine stale codepoints. Use the mapping shipped with each actual font.
 const mapping=new Map([...read(dir+'style.css').matchAll(/\.ph-([\w-]+):before\s*\{\s*content:\s*"\\([\da-f]+)/g)].map(m=>[m[1],parseInt(m[2],16)]))
 for(const {name} of icons){
  const cp=mapping.get(name)
  if(!cp||!font.hasGlyphForCodePoint(cp)||(points.has(name)&&points.get(name)!==cp))throw Error(file+': '+name)
  points.set(name,cp)
 }
 if(new Set(points.values()).size!==1512)throw Error('Not all glyphs are distinct')
 fonts.push(font)
 fs.copyFileSync(dir+file,root+'Fonts/'+file)
 total+=fs.statSync(dir+file).size
}
const css=read(src+'@phosphor-icons/web/src/duotone/style.css')
const top=new Map([...css.matchAll(/\.ph-([\w-]+):after\s*{\s*content:\s*"\\([\da-f]+)"/g)].map(m=>[m[1],parseInt(m[2],16)]))
if(top.size!==1510)throw Error('unexpected duotone mapping')
const extra={fire:'必考 重点 热门',star:'收藏 重点',sigma:'求和 数学',alarm:'闹钟 提醒',clock:'闹钟 时间',check:'正确 对勾',x:'错误',pi:'圆周率 数学'}
write('phosphor/catalog.json',icons.map(({name:id,tags})=>{
 const cp=points.get(id)
 const cat=/arrow|caret|chat|highlighter/.test(id)?3:/clock|timer|alarm|calendar|hourglass|watch/.test(id)?4:/^(pi|sigma|math|atom|function|flask|calculator|graph|radical|angle|cube|sphere|triangle|divide|minus|plus|equals|percent|infinity|test-tube|vector|ruler|compass|intersect|polygon)/.test(id)?2:/book|exam|student|graduation|pencil|pen$|note|star|check|teacher|chalkboard|fire|flag|medal|trophy|brain|lightbulb|seal|^x$/.test(id)?1:0
 const upper=top.get(id)
 if(upper&&!fonts[3].hasGlyphForCodePoint(upper))throw Error(id)
 return {id,cp,upper,cat,zh:id.split('-').map(k=>dict[k]).join(''),tags:[extra[id],cat===2?'数学 理科':'',...tags].filter(Boolean).join(' ')}
}))
const emoji=[]
for(const [,name,p,zh] of JSON.parse(read('scripts/fluent-sources.json')).items){
 const id=path.basename(p,'_color.svg'), file=id+'.webp'
 const cat=/heart|kiss|love|hundred|sparkling/.test(name)?4:/think|monocle|confus|eyebrow|question|neutral|nerd|hushed|surpris|astonish|mouth|speech/.test(name)?2:/smil|grin|laugh|joy|wink|partying|star-struck|relieved|hug|salut|savor|tongue|cool|halo/.test(name)?1:3
 const input=process.argv[3]+'/'+p
 const meta=path.dirname(path.dirname(input))+'/metadata.json'
 if(fs.existsSync(input)&&JSON.parse(read(meta)).group!=='Smileys & Emotion') throw Error(input)
 await sharp(fs.existsSync(input)?input:process.argv[3]+'/'+path.basename(p),{density:576}).resize(256,256).webp({quality:87}).toFile(dest+'fluent_smileys/'+file)
 emoji.push({id,zh,cat,file,tags:name})
}
write('fluent_smileys/manifest.json',emoji)
fs.writeFileSync(dest+'phosphor/LICENSE.txt',['core','web'].map(p=>read(src+'@phosphor-icons/'+p+'/LICENSE').replace(/\r/g,'').trim()).join('\n\n')+'\n')
fs.copyFileSync(process.argv[3]+'/LICENSE',dest+'fluent_smileys/LICENSE.txt')
for(const file of fs.readdirSync(dest,{recursive:true}))if(fs.statSync(dest+file).isFile())total+=fs.statSync(dest+file).size
console.log(icons.length,emoji.length,total)
if(total>3500000)throw Error('over budget')
