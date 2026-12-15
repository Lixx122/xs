'use strict';
// Same offline text conversion on JavaScriptCore and Android. Never mount imported markup.
function parseBook({name,text='',files={},binary='',images=[],sections={},wordSize=0,id=''}){
 const ext=name.toLowerCase().split('.').pop(), chapters=[];
 let title='',author='',total=0,embedded='';
 const available=new Set(images),covers=[];
 function candidate(path){
  if(available.has(path)&&covers.length<12&&!covers.includes(path))covers.push(path)
 }
 function picture(base,src){
  if(!src||/^(?:[a-z]+:|\/\/)/i.test(src))return;
  try{
   const path=ref(base,src.split('?')[0]);
   if(available.has(path))candidate(path);
   else if(Object.hasOwnProperty.call(files,path))illustrations(path,files[path])
  }catch{} // A bad cover path must not prevent importing the text.
 }
 function illustrations(base,markup){
  for(const m of markup.matchAll(/<(?:[\w.-]+:)?(?:img|image)\b[^>]*>/gi)){
   const src=attr(m[0],'src')||attr(m[0],'(?:xlink:)?href');
   if(!src||/^(?:[a-z]+:|\/\/)/i.test(src))continue;
   try{candidate(ref(base,src.split('?')[0]))}catch{}
   if(covers.length===12)break
  }
 }
 const fail=msg=>{throw Error(msg)};
 const entries=Object.keys(files).sort((a,b)=>a.localeCompare(b,'en',{numeric:true}));
 const need=k=>Object.prototype.hasOwnProperty.call(files,k)?files[k]:fail('文档缺少 '+k);
 const entities={amp:'&',lt:'<',gt:'>',quot:'"',apos:"'",nbsp:' ',mdash:'—',ndash:'–',hellip:'…',ldquo:'“',rdquo:'”',lsquo:'‘',rsquo:'’'};
 const unescape=s=>s.replace(/&(#x[\da-f]+|#\d+|[a-z]+);/gi,(full,key)=>{
  if(key[0]!=='#')return Object.prototype.hasOwnProperty.call(entities,key)?entities[key]:full;
  const n=key[1].toLowerCase()==='x'?parseInt(key.slice(2),16):Number(key.slice(1));
  return n>0&&n<=0x10ffff?String.fromCodePoint(n):''
 });
 const xml=s=>s.replace(/<(\/?)[\w.-]+:/g,'<$1');
 const attr=(tag,key)=>unescape((tag.match(new RegExp('\\s'+key+'\\s*=\\s*(["\\x27])([^"\\x27]*)\\1','i'))||[])[2]||'');
 const content=(s,key)=>(s.match(new RegExp('<'+key+'\\b[^>]*>([\\s\\S]*?)</'+key+'>','i'))||[])[1]||'';
 function plain(s){
  return unescape(xml(s).replace(/<!--[\s\S]*?-->/g,'').replace(/<(head|style|script|binary|svg|iframe|noscript)\b[^>]*>[\s\S]*?<\/\1\s*>/gi,'')
   .replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g,'$1').replace(/<tab\b[^>]*>|<\/(?:td|th|tc|table-cell)>/gi,'  ')
   .replace(/<\/?(?:br|hr|p|h[1-6]?|li|div|section|tr|title|line-break|v|table-row|page|blockquote)\b[^>]*>/gi,'\n')
   .replace(/<[^>]*>/g,'')).split(/\r?\n/).map(t=>t.trim()).filter(Boolean).join('\n')
 }
 function add(label,raw,split=false){
  if(!raw)return;
  total+=raw.length;
  if(total>20000000||/[\u0000-\u0008\u000e-\u001a]/.test(raw))fail('正文过大或包含无法读取的二进制内容');
  let heading=label||'正文',body=[],size=0,part=1;
  function flush(){
   if(!body.length)return;
   if(chapters.length>=12000)fail('章节过多');
   chapters.push({title:heading+(part>1?' · '+part:''),text:body.join('\n')});part++;body=[];size=0;
  }
  for(let line of raw.replace(/^\uFEFF/,'').split(/\r\n?|\n/)){
   line=line.trim();if(!line)continue;
   if(split&&line.length<90&&/^(?:第[零一二三四五六七八九十百千万两〇\d]+[部卷回章节篇]|chapter\s+[ivxlcdm\d]+\b|#{1,6}\s)/i.test(line)){
    if(!body.length&&heading!==label&&heading!=='正文')body.push(heading);
    flush();heading=line.replace(/^#+\s+/,'');part=1;continue
   }
   for(let start=0;start<line.length;){
    let end=Math.min(start+12000,line.length);
    if(end<line.length&&/[\uD800-\uDBFF]/.test(line[end-1]))end--;
    if(size+end-start>16000)flush();
    body.push(line.slice(start,end));size+=end-start;start=end
   }
  }
  if(!body.length&&heading!==label&&heading!=='正文'&&part===1)body.push(heading);
  flush()
 }
 function html(s,label){
  s=xml(s);
  const h=plain(content(s,'h1')||content(s,'h2'));
  const body=plain(content(s,'body')||s);
  if(!body)return;
  const heading=h||plain(content(s,'title'))||label;
  add(heading,h&&body.startsWith(h+'\n')?body.slice(h.length+1):body,!h)
 }
 function ref(base,path){
  const parts=path.startsWith('/')?[]:base.split('/');parts.pop();
  for(const part of decodeURIComponent(path.split('#')[0]).split('/')){
   if(part==='..'){if(!parts.length)fail('不正确的章节路径');parts.pop()}
   else if(part&&part!=='.')parts.push(part)
  }
  return parts.join('/')
 }
 function fiction(s){
  s=xml(s);title=plain(content(s,'book-title'));author=plain(content(s,'author'));
  const body=content(s,'body');if(!body)fail('缺少 FB2 正文');
  for(const sec of body.split(/<section\b[^>]*>/i)){
   const h=plain(content(sec,'title'));add(h,plain(sec.replace(/<title\b[^>]*>[\s\S]*?<\/title>/i,'')),!h)
  }
 }
 const encryption=files['META-INF/encryption.xml'];
 if(encryption){
  const methods=xml(encryption).match(/<EncryptionMethod\b[^>]*>/gi)||[];
  const targets=xml(encryption).match(/<CipherReference\b[^>]*>/gi)||[];
  if(!methods.length||!targets.length||methods.some(m=>!/(?:idpf\.org\/2008\/embedding|adobe\.com\/pdf\/enc#RC)$/i.test(attr(m,'Algorithm')))||targets.some(m=>!/\.(?:ttf|otf|woff2?)$/i.test(attr(m,'URI'))))fail('不支持加密文档')
 }
 if(['epub','epubd','equb'].includes(ext)||files['META-INF/container.xml']){
  const root=xml(files['META-INF/container.xml']||'').match(/<rootfile\b[^>]*>/i);
  const pkg=root?ref('',attr(root[0],'full-path')):entries.find(n=>/\.opf$/i.test(n));
  if(!pkg)fail('找不到 EPUB 目录，请检查文件是否完整');
  const opf=xml(need(pkg));
  title=plain(content(opf,'title'));author=plain(content(opf,'creator'));
  const items=new Map(),manifest=opf.match(/<item\b[^>]*>/gi)||[];
  for(const item of manifest){
   items.set(attr(item,'id'),attr(item,'href'));
   if(attr(item,'properties').split(/\s+/).includes('cover-image'))picture(pkg,attr(item,'href'))
  }
  for(const m of opf.match(/<meta\b[^>]*>/gi)||[])if(attr(m,'name').toLowerCase()==='cover')picture(pkg,items.get(attr(m,'content')));
  for(const m of opf.match(/<reference\b[^>]*>/gi)||[])if(attr(m,'type')==='cover')picture(pkg,attr(m,'href'));
  for(const [id,href] of items)if(/cover|封面/i.test(id+' '+href))picture(pkg,href);
  let i=0;
  for(const el of content(opf,'spine').match(/<itemref\b[^>]*>/gi)||[]){
   const href=items.get(attr(el,'idref'));if(!href)fail('EPUB 阅读顺序不完整');
   const path=ref(pkg,href);
   if(available.has(path)){candidate(path);continue}
   if(Object.prototype.hasOwnProperty.call(sections,path)){chapters.push(...sections[path]);continue}
   if(/\.(?:svg|jpe?g|png)$/i.test(path)&&!files[path])continue;
   const markup=need(path);
   illustrations(path,markup);html(markup,'第 '+(++i)+' 节')
  }
 }else if(['docx','docm','dotx','doc'].includes(ext)&&!binary&&!wordSize){
  title=plain(content(xml(files['docProps/core.xml']||''),'title'));
  const rels=new Map();
  for(const link of (files['word/_rels/document.xml.rels']||'').match(/<Relationship\b[^>]*>/gi)||[]){
   if(attr(link,'TargetMode')!=='External')rels.set(attr(link,'Id'),attr(link,'Target'))
  }
  const doc=files['word/document.xml']||'';
  for(const im of doc.match(/<(?:\w+:)?(?:blip|imagedata)\b[^>]*>/gi)||[])picture('word/document.xml',rels.get(attr(im,'r:embed')||attr(im,'r:id')));
  for(const path of images)if(/^word\/media\//i.test(path))candidate(path);
  if(sections['word/document.xml'])chapters.push(...sections['word/document.xml']);
  else add('',plain(need('word/document.xml')),true)
 }else if(ext==='doc'){
  const legacy=wordDocument(binary,wordSize,id);embedded=legacy.embedded;add('',legacy.text,true)
 }else if(['pptx','ppsx','pptm'].includes(ext)){
  for(const k of entries.filter(k=>/^ppt\/slides\/slide\d+\.xml$/i.test(k)))add('幻灯片 '+k.match(/\d+/)[0],plain(files[k]))
 }else if(['xlsx','xlsm'].includes(ext)){
  const values=(files['xl/sharedStrings.xml']?.match(/<si\b[^>]*>[\s\S]*?<\/si>/gi)||[]).map(plain);
  for(const k of entries.filter(k=>/^xl\/worksheets\/sheet\d+\.xml$/i.test(k))){
   const rows=(files[k].match(/<row\b[^>]*>[\s\S]*?<\/row>/gi)||[]).map(row=>
    (row.match(/<c\b[^>]*>[\s\S]*?<\/c>/gi)||[]).map(c=>attr(c.split('>')[0],'t')==='s'?values[Number(content(c,'v'))]:plain(c)).join('  '));
   add('工作表 '+k.match(/\d+/)[0],rows.join('\n'))
  }
 }else if(['odt','ods','odp','ott'].includes(ext))add('',plain(need('content.xml')),true);
 else if(['mobi','azw','azw3','prc','pdb'].includes(ext)){
  const t=palmText(binary);
  if(/<html|<p[ >]|<body/i.test(t))html(t,'正文');else add('',t,true)
 }else if(ext==='fb2')fiction(text);
 else if(ext==='zip'||ext==='fbz'){
  for(const k of entries){
   if(/\.fb2$/i.test(k))fiction(files[k]);
   else if(/\.x?html?$/i.test(k))html(files[k],k);
   else if(/\.(txt|md|markdown)$/i.test(k))add(k,files[k],true)
  }
 }else if(['html','htm','xhtml','xht','shtml'].includes(ext)){
  title=plain(content(text,'title'));html(text,title)
 }else if(['xml','fodt','fods','fodp','opml'].includes(ext)){
  if(ext==='opml')add('',(text.match(/<outline\b[^>]*>/gi)||[]).map(t=>attr(t,'text')||attr(t,'title')).join('\n'));
  else add('',plain(text),true)
 }else if(ext==='rtf'){
  if(!text.startsWith('{\\rtf'))fail('无效的 RTF 文档');
  let body='',hide=false,stack=[];
  for(const [word] of text.matchAll(/\\(?:[a-z]+-?\d* ?|'[0-9a-f]{2}|.)|[{}]|[^\\{}]+/gi)){
   if(word==='{')stack.push(hide);
   else if(word==='}')hide=stack.pop();
   else if(/^\\(?:fonttbl|colortbl|stylesheet|pict|object|info|\*)/.test(word))hide=true;
   else if(!hide){
    if(word[0]!=='\\')body+=word;
    else if(/^\\(?:par|line|tab)\b/.test(word))body+='\n';
    else if(/^\\u-?\d/.test(word))body+=String.fromCharCode(parseInt(word.slice(2)));
    else if(word[1]==="'")body+=String.fromCharCode(parseInt(word.slice(2),16));
    else if(word.length===2)body+=word[1]
   }
  }
  add('',body.replace(/([\u0080-\uffff])\?/g,'$1'),true)
 }else if(['srt','vtt','lrc','ass','ssa'].includes(ext)){
  add('',text.replace(/^WEBVTT.*$|^\d+\s*$|^.*-->.*$/gm,'').replace(/\[[\d:.]+\]/g,'').replace(/^Dialogue:(?:[^,]*,){9}/gm,'').replace(/\\N/g,'\n'))
 }else if(['txt','text','md','markdown','mdown','mkd','rst','org','asciidoc','adoc','tex','log','csv','tsv'].includes(ext)){
  add('',text.replace(/^.*\*\*\* START OF .*$/m,'').replace(/^\*\*\* END OF [\s\S]*$/m,''),true)
 }else fail('暂不支持这个格式，请选择 EPUB、PDF、TXT、DOCX 等本地文件');
 if(!chapters.length&&covers.length)return {title,author,covers,chapters,imageOnly:true};
 if(!chapters.length)fail('未找到正文，可能是图片版、加密或损坏的文档');
 for(const path of images)if(/cover|封面/i.test(path))candidate(path);
 for(const path of images)candidate(path);
 return {title:title.slice(0,250),author:author.slice(0,120),chapters,covers,embedded}
}


// Palm Database text records. Only unencrypted, raw or PalmDOC-compressed text.
function decode64(encoded){
 const fail=()=>{throw Error('电子书损坏、已加密或压缩方式不支持')};
 const alphabet='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
 const bytes=new Uint8Array(Math.floor(encoded.length*3/4));
 let end=0,acc=0,bits=0;
 for(let i=0;i<encoded.length&&encoded[i]!=='=';i++){
  const n=alphabet.indexOf(encoded[i]);if(n<0)fail();
  acc=(acc<<6)|n;bits+=6;
  if(bits>=8){bits-=8;bytes[end++]=(acc>>bits)&255}
 }
 return bytes.subarray(0,end)
}
function palmText(encoded){
 const fail=()=>{throw Error('电子书损坏、已加密或压缩方式不支持')};
 const bytes=decode64(encoded),end=bytes.length;
 if(end<94)fail();
 const data=new DataView(bytes.buffer,0,end);
 const u16=i=>data.getUint16(i),u32=i=>data.getUint32(i);
 const records=u16(76),offset=n=>n===records?end:u32(78+n*8);
 const head=offset(0),compression=u16(head),size=u32(head+4),count=u16(head+8);
 if(!size||size>16000000||!count||count>=records||u16(head+12)!==0||![1,2].includes(compression))fail();
 const mobi=u32(head+16)===0x4d4f4249;
 if(!mobi&&u32(60)!==0x54455874)fail();
 const utf8=mobi&&u32(head+28)===65001;
 const flags=mobi&&u32(head+20)>=228?u16(head+242):0;
 const out=new Uint8Array(size);let pos=0;
 for(let r=1;r<=count;r++){
  let i=offset(r),stop=offset(r+1);
  if(i>=stop||stop>end)fail();
  for(let mask=flags>>>1;mask;mask>>>=1){
   if(!(mask&1))continue;
   let length=0;
   for(let j=0;j<4;j++){
    const c=bytes[stop-1-j];length|=(c&127)<<(7*j);
    if(c&128)break;
   }
   stop-=length
  }
  if(flags&1)stop-=(bytes[stop-1]&3)+1;
  const base=pos;
  while(i<stop&&pos<size){
   const c=bytes[i++];
   if(compression===1||c===0||c>=9&&c<128)out[pos++]=c;
   else if(c<9){
    if(i+c>stop)fail();
    for(let j=0;j<c;j++)out[pos++]=bytes[i++]
   }else if(c>=192){out[pos++]=32;out[pos++]=c^128}
   else {
    if(i>=stop)fail();
    const pair=((c&63)<<8)|bytes[i++],dist=pair>>3;
    if(!dist||dist>pos-base)fail();
    for(let j=0;j<(pair&7)+3;j++){out[pos]=out[pos-dist];pos++}
   }
  }
 }
 if(pos<size)fail();
 let result='';
 for(let i=0;i<size;i+=4096)result+=String.fromCharCode(...out.subarray(i,i+4096));
 return (utf8?decodeURIComponent(result.replace(/%|[\x80-\xff]/g,c=>'%'+c.charCodeAt(0).toString(16))):result).replace(/\0/g,'')
}

// Word 97–2003: read only the main story and the first embedded PNG/JPEG.
// Never open links, OLE objects, field instructions or macros.
function wordDocument(binary,wordSize,id){
 // Large compound files often consist mostly of pictures. Fetch only requested sectors.
 let at=-1,chunk;
 const raw=wordSize?{length:wordSize,subarray(start,end){
  if(start<0||end>wordSize||end-start>4096)throw Error("文档数据不完整");
  if(at<0||start<at||end>at+chunk.length){
   at=Math.floor(start/131072)*131072;
   const b=typeof readWordBytes==='function'?readWordBytes(at):ReaderHost.wordBytes(id,at);
   chunk=decode64(b)
  }
  return chunk.subarray(start-at,end-at)
 }}:decode64(binary);
 const bad=()=>{throw Error('无法读取此 DOC，请另存为 DOCX 或 PDF')};
 const view=a=>new DataView(a.buffer,a.byteOffset,a.length);
 const u=(v,p)=>v.getUint32(p,true),h=(v,p)=>v.getUint16(p,true);
 const header=view(raw.subarray(0,512)),sector=2**h(header,30);
 if(u(header,0)!==0xe011cfd0||u(header,4)!==0xe11ab1a1||![512,4096].includes(sector)||h(header,32)!==6)bad();
 const block=i=>{
  const start=(i+1)*sector;
  if(start+sector>raw.length)bad();
  return raw.subarray(start,start+sector)
 };
 const fat=[],nf=u(header,44);
 function collect(v,p,end){
  for(;p<end&&fat.length<nf;p+=4)fat.push(view(block(u(v,p))))
 }
 collect(header,76,512);
 let next=u(header,68);
 for(let i=0;fat.length<nf&&i<32;i++){
  const extra=view(block(next));collect(extra,0,sector-4);next=u(extra,sector-4)
 }
 if(fat.length!==nf)bad();
 function chain(first,size,mini=false){
  if(size>raw.length)bad();
  const output=new Uint8Array(size),used=new Set();
  let pos=0,i=first;
  while(i!==0xfffffffe&&pos<size){
   if(used.has(i))bad();used.add(i);
   const part=mini?root.subarray(i*64,(i+1)*64):block(i);
   if(!part.length)bad();
   const n=Math.min(size-pos,part.length);
   output.set(part.subarray(0,n),pos);pos+=n;
   i=mini?u(small,i*4):u(fat[Math.floor(i*4/sector)]||bad(),i*4%sector)
  }
  return output.subarray(0,pos)
 }
 const directory=chain(u(header,48),Math.min(raw.length,1048576)),dv=view(directory),streams=new Map();
 for(let p=0;p+128<=directory.length;p+=128){
  if(![2,5].includes(directory[p+66]))continue;
  let k='';
  for(let j=0;j<Math.min(64,h(dv,p+64)-2);j+=2)k+=String.fromCharCode(h(dv,p+j));
  streams.set(k,[u(dv,p+116),u(dv,p+120)])
 }
 let root,small;
 function stream(name,cap=raw.length){
  const entry=streams.get(name);if(!entry)bad();
  const mini=entry[1]<4096;
  if(mini&&!root){
   root=chain(...streams.get('Root Entry'));
   small=view(chain(u(header,60),u(header,64)*sector))
  }
  return chain(entry[0],Math.min(cap,entry[1]),mini)
 }
 const doc=stream('WordDocument'),w=view(doc),flags=h(w,10);
 if(h(w,0)!==0xa5ec||flags&0x8100)bad();
 const table=stream(flags&512?'1Table':'0Table'),t=view(table);
 let p=u(w,418);
 while(table[p]===1)p+=3+h(t,p+1);
 if(table[p]!==2)bad();
 const pieces=(u(t,p+1)-4)/12,limit=u(w,76);
 if(!Number.isInteger(pieces)||pieces<1||pieces>200000||!limit||limit>16000000)bad();
 p+=5;
 let text='',cursor=0;
 for(let i=0;i<pieces&&cursor<limit;i++){
  const end=Math.min(limit,u(t,p+(i+1)*4));
  if(u(t,p+i*4)!==cursor||end<cursor)bad();
  const fc=u(t,p+4*(pieces+1)+8*i+2),narrow=fc&0x40000000;
  let off=narrow?(fc&0x3fffffff)>>>1:fc;
  if(off+(end-cursor)*(narrow?1:2)>doc.length)bad();
  while(cursor<end){
   const a=[];
   for(let j=0;j<4096&&cursor<end;j++,cursor++){
    a.push(narrow?doc[off]:h(w,off));off+=narrow?1:2
   }
   text+=String.fromCharCode(...a)
  }
 }
 if(cursor!==limit)bad();
 let embedded='';
 for(const name of ['Data',flags&512?'1Table':'0Table']){
  if(!streams.has(name))continue;
  const data=name==='Data'?stream(name,8000000):table;
  let start=-1,stop=-1,jpeg=false;
  for(let i=0;i<data.length-1;i++){
   if(start<0){
    jpeg=data[i]===255&&data[i+1]===216&&data[i+2]===255;
    if(jpeg||data[i]===137&&data[i+1]===80&&data[i+2]===78&&data[i+3]===71)start=i
   }else if(jpeg?data[i]===255&&data[i+1]===217:data[i]===73&&data[i+1]===69&&data[i+2]===78&&data[i+3]===68){
    stop=i+(jpeg?2:8);break
   }
  }
  if(stop>start&&start>=0&&stop-start<6000000){
   const abc='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
   for(let j=start;j<stop;j+=3){
    const x=data[j]<<16|(j+1<stop?data[j+1]<<8:0)|(j+2<stop?data[j+2]:0);
    embedded+=abc[x>>>18]+abc[x>>>12&63]+(j+1<stop?abc[x>>>6&63]:'=')+(j+2<stop?abc[x&63]:'=')
   }
   break
  }
 }
 return {embedded,text:text.replace(/\x13[^\x14\x15]*(?:\x14|\x15)/g,'').replace(/[\x07\x0b\x0c\r]/g,'\n').replace(/[\x00-\x08\x0e-\x1f]/g,'')}
}
