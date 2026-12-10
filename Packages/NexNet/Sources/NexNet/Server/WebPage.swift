import Foundation

/// The single-page web app the Wi-Fi transfer server serves (dark, no external assets).
enum WebPage {
    static let style = #"""
    :root{color-scheme:dark light;--bg:#0b0d10;--card:#15181d;--line:#262a31;--fg:#e8eaed;--dim:#9aa0a6;--acc:#22d3ee;--bad:#f87171}
    @media (prefers-color-scheme: light){:root{--bg:#f5f6f8;--card:#fff;--line:#e2e5e9;--fg:#111;--dim:#5f6368;--acc:#0891b2}}
    *{box-sizing:border-box}body{margin:0;font:15px/1.4 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;background:var(--bg);color:var(--fg)}
    header{position:sticky;top:0;background:var(--bg);border-bottom:1px solid var(--line);padding:14px 20px;display:flex;gap:12px;align-items:center;flex-wrap:wrap;z-index:2}
    h1{font-size:18px;margin:0 12px 0 0}h1 span{color:var(--acc)}
    button,.btn{background:var(--card);color:var(--fg);border:1px solid var(--line);border-radius:10px;padding:8px 14px;font:inherit;cursor:pointer}
    button.primary{background:var(--acc);color:#001;border-color:var(--acc);font-weight:600}button:disabled{opacity:.4;cursor:default}
    main{max-width:1100px;margin:0 auto;padding:16px 20px 80px}
    #crumbs a{color:var(--acc);text-decoration:none;cursor:pointer}#crumbs{margin:6px 0 14px;color:var(--dim)}
    table{width:100%;border-collapse:collapse;background:var(--card);border:1px solid var(--line);border-radius:14px;overflow:hidden}
    td,th{padding:10px 12px;border-bottom:1px solid var(--line);text-align:left;white-space:nowrap}th{color:var(--dim);font-weight:500;font-size:13px}
    td.name{width:100%;white-space:normal;word-break:break-all}td.name a{color:var(--fg);text-decoration:none;cursor:pointer}
    tr:last-child td{border-bottom:0}tr:hover td{background:rgba(127,127,127,.06)}.dim{color:var(--dim);font-size:13px}
    .icon{display:inline-block;width:22px;text-align:center;margin-right:6px}
    #drop{position:fixed;inset:0;background:rgba(34,211,238,.12);border:3px dashed var(--acc);display:none;align-items:center;justify-content:center;font-size:22px;z-index:5}
    #queue{position:fixed;right:16px;bottom:16px;width:min(380px,calc(100% - 32px));background:var(--card);border:1px solid var(--line);border-radius:14px;padding:10px 14px;display:none;z-index:4}
    .bar{height:6px;background:var(--line);border-radius:3px;overflow:hidden;margin-top:4px}.bar i{display:block;height:100%;background:var(--acc);width:0}
    #preview{position:fixed;inset:0;background:rgba(0,0,0,.85);display:none;align-items:center;justify-content:center;z-index:6;flex-direction:column;gap:10px}
    #preview img,#preview video{max-width:94vw;max-height:84vh;border-radius:8px}#preview audio{width:min(600px,90vw)}
    .actions button{padding:4px 8px;font-size:13px;margin-left:4px}input[type=checkbox]{width:18px;height:18px}
    .free{margin-left:auto;color:var(--dim);font-size:13px}form.login{max-width:340px;margin:18vh auto;background:var(--card);border:1px solid var(--line);border-radius:18px;padding:28px}
    form.login input{width:100%;font:inherit;font-size:22px;letter-spacing:6px;text-align:center;padding:10px;border-radius:10px;border:1px solid var(--line);background:var(--bg);color:var(--fg);margin:14px 0}
    .err{color:var(--bad)}
    """#

    static func login(error: Bool) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>NexUtility</title><style>\(style)</style></head>
        <body><form class="login" method="post" action="/api/login"><h1>Nex<span>Utility</span></h1><p class="dim">Enter the PIN shown on the iPhone or iPad.</p>
        <input name="pin" type="password" inputmode="numeric" autocomplete="one-time-code" autofocus>
        \(error ? "<p class=\"err\">Wrong PIN. Try again.</p>" : "")
        <button class="primary" style="width:100%">Open</button></form></body></html>
        """
    }

    static func app(readOnly: Bool, webDAV: Bool) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>NexUtility Files</title><style>\(style)</style></head>
        <body><header><h1>Nex<span>Utility</span></h1>
        \(readOnly ? "<span class=\"dim\">Read-only</span>" : """
        <button class="primary" onclick="pick(false)">Upload files</button><button onclick="pick(true)">Upload folder</button><button onclick="mkdir()">New folder</button>
        """)
        <button id="zipSel" onclick="zipSelected()" disabled>Download selected</button><span class="free" id="free"></span></header>
        <main><div id="crumbs"></div><table><thead><tr><th><input type="checkbox" id="all" onclick="selAll(this.checked)"></th><th>Name</th><th>Size</th><th>Modified</th><th></th></tr></thead><tbody id="list"></tbody></table>
        \(webDAV ? "<p class=\"dim\" style=\"margin-top:18px\">Mount as a drive: Finder › Go › Connect to Server, or Windows › Map network drive, with <b id=\"dav\"></b></p>" : "")
        </main>
        <input type="file" id="files" multiple hidden><input type="file" id="folder" webkitdirectory multiple hidden>
        <div id="drop">Drop files to upload</div><div id="queue"></div><div id="preview" onclick="closePreview(event)"></div>
        <script>
        const RO=\(readOnly ? "true" : "false");let cwd="/";let items=[];
        const $=s=>document.querySelector(s);const enc=p=>p.split('/').map(encodeURIComponent).join('/');
        const join=(a,b)=>(a.endsWith('/')?a:a+'/')+b;
        function size(n){if(n<1024)return n+' B';const u=['KB','MB','GB','TB'];let i=-1;do{n/=1024;i++}while(n>=1024&&i<3);return n.toFixed(n<10?1:0)+' '+u[i]}
        function esc(s){return s.replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]))}
        function icon(it){if(it.dir)return'📁';const e=it.name.split('.').pop().toLowerCase();if(['jpg','jpeg','png','gif','heic','webp','svg'].includes(e))return'🖼️';if(['mp4','mov','m4v','webm'].includes(e))return'🎬';if(['mp3','m4a','wav','flac','aac','ogg'].includes(e))return'🎵';if(['zip','rar','7z','tar','gz'].includes(e))return'🗜️';if(e==='pdf')return'📕';return'📄'}
        async function load(p){cwd=p;const r=await fetch('/api/list?path='+encodeURIComponent(p));if(r.status===401){location.reload();return}const j=await r.json();items=j.items;render();
          $('#free').textContent=j.free?size(j.free)+' free':'';const d=$('#dav');if(d)d.textContent=location.origin+'/dav/';}
        let crumbPaths=[];
        function render(){const parts=cwd.split('/').filter(Boolean);let acc='';crumbPaths=['/'];let h='<a onclick="load(crumbPaths[0])">Files</a>';
          parts.forEach((p,i)=>{acc+='/'+p;crumbPaths.push(acc);h+=' › <a onclick="load(crumbPaths['+(i+1)+'])">'+esc(p)+'</a>'});$('#crumbs').innerHTML=h;
          $('#list').innerHTML=items.length?items.map((it,i)=>'<tr><td><input type="checkbox" class="sel" data-i="'+i+'" onchange="selChanged()"></td><td class="name"><span class="icon">'+icon(it)+'</span><a onclick="openItem('+i+')">'+esc(it.name)+'</a></td><td class="dim">'+(it.dir?'':size(it.size))+'</td><td class="dim">'+new Date(it.mtime*1000).toLocaleString()+'</td><td class="actions">'+(it.dir?'<button onclick="zipOne('+i+')">Zip</button>':'<button onclick="dl('+i+')">Download</button>')+(RO?'':'<button onclick="ren('+i+')">Rename</button><button onclick="del('+i+')">Delete</button>')+'</td></tr>').join(''):'<tr><td></td><td class="dim" colspan="4">This folder is empty'+(RO?'':' — drop files here')+'</td></tr>';
          $('#all').checked=false;selChanged()}
        function path(i){return join(cwd,items[i].name)}
        function openItem(i){const it=items[i];if(it.dir)return load(path(i));const e=it.name.split('.').pop().toLowerCase();const u='/dl'+enc(path(i))+'?inline=1';
          let el=null;if(['jpg','jpeg','png','gif','webp','svg','heic'].includes(e))el='<img src="'+u+'">';else if(['mp4','mov','m4v','webm'].includes(e))el='<video src="'+u+'" controls autoplay></video>';else if(['mp3','m4a','wav','aac','flac','ogg'].includes(e))el='<audio src="'+u+'" controls autoplay></audio>';
          if(el){$('#preview').innerHTML=el+'<div><button onclick="dl('+i+')">Download</button> <button onclick="closePreview()">Close</button></div>';$('#preview').style.display='flex'}else window.open(u,'_blank')}
        function closePreview(e){if(e&&e.target!==$('#preview'))return;$('#preview').style.display='none';$('#preview').innerHTML=''}
        function dl(i){const a=document.createElement('a');a.href='/dl'+enc(path(i));a.download=items[i].name;document.body.appendChild(a);a.click();a.remove()}
        function zipOne(i){location.href='/zip'+enc(path(i))}
        function selected(){return [...document.querySelectorAll('.sel:checked')].map(c=>items[+c.dataset.i].name)}
        function selChanged(){$('#zipSel').disabled=selected().length===0}
        function selAll(v){document.querySelectorAll('.sel').forEach(c=>c.checked=v);selChanged()}
        function zipSelected(){const s=selected();if(!s.length)return;location.href='/zip'+enc(cwd)+'?names='+encodeURIComponent(s.join('\\n'))}
        async function post(u){const r=await fetch(u,{method:'POST'});if(!r.ok)alert(await r.text());load(cwd)}
        function mkdir(){const n=prompt('Folder name');if(n)post('/api/mkdir?path='+encodeURIComponent(join(cwd,n)))}
        function ren(i){const n=prompt('New name',items[i].name);if(n&&n!==items[i].name)post('/api/rename?path='+encodeURIComponent(path(i))+'&to='+encodeURIComponent(n))}
        function del(i){if(confirm('Delete '+items[i].name+'?'))post('/api/delete?path='+encodeURIComponent(path(i)))}
        function pick(folder){(folder?$('#folder'):$('#files')).click()}
        $('#files').onchange=e=>{upload([...e.target.files].map(f=>({f,rel:f.name})));e.target.value=''};
        $('#folder').onchange=e=>{upload([...e.target.files].map(f=>({f,rel:f.webkitRelativePath||f.name})));e.target.value=''};
        let queue=[],busy=false,done=0,total=0;
        function upload(list){if(RO||!list.length)return;queue.push(...list.map(x=>({...x,dir:cwd})));total+=list.length;$('#queue').style.display='block';if(!busy)next()}
        function next(){const q=queue.shift();if(!q){busy=false;$('#queue').innerHTML='Uploaded '+done+' file'+(done===1?'':'s')+' ✓';setTimeout(()=>{if(!busy){$('#queue').style.display='none';done=0;total=0}},3000);load(cwd);return}
          busy=true;const x=new XMLHttpRequest();x.open('PUT','/up'+enc(join(q.dir,q.rel)));
          x.upload.onprogress=e=>{const p=e.lengthComputable?e.loaded/e.total:0;$('#queue').innerHTML='<div>'+(done+1)+' of '+total+': '+esc(q.rel)+'</div><div class="dim">'+size(e.loaded)+' of '+size(q.f.size)+'</div><div class="bar"><i style="width:'+(p*100).toFixed(1)+'%"></i></div>'};
          x.onload=()=>{if(x.status>=300)alert('Upload failed: '+x.responseText);done++;next()};x.onerror=()=>{alert('Upload of '+q.rel+' failed. Is the app still open?');next()};x.send(q.f)}
        let dragDepth=0;window.addEventListener('dragenter',e=>{if(RO)return;e.preventDefault();dragDepth++;$('#drop').style.display='flex'});
        window.addEventListener('dragleave',e=>{dragDepth--;if(dragDepth<=0){dragDepth=0;$('#drop').style.display='none'}});
        window.addEventListener('dragover',e=>e.preventDefault());
        window.addEventListener('drop',async e=>{e.preventDefault();dragDepth=0;$('#drop').style.display='none';if(RO)return;const out=[];
          const walk=(entry,prefix)=>new Promise(res=>{if(entry.isFile){entry.file(f=>{out.push({f,rel:prefix+f.name});res()},()=>res())}else if(entry.isDirectory){const r=entry.createReader();const all=[];const read=()=>r.readEntries(async es=>{if(!es.length){for(const x of all)await walk(x,prefix+entry.name+'/');res()}else{all.push(...es);read()}},()=>res());read()}else res()});
          const its=[...e.dataTransfer.items].map(i=>i.webkitGetAsEntry&&i.webkitGetAsEntry()).filter(Boolean);
          if(its.length){for(const it of its)await walk(it,'')}else{for(const f of e.dataTransfer.files)out.push({f,rel:f.name})}upload(out)});
        load('/');
        </script></body></html>
        """
    }
}
