var J=document.getElementById("app"),O=document.getElementById("picker"),L="overview",Z=[];function N(G){return String(G??"").replace(/[&<>"']/g,(z)=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"})[z])}function _(G){if(!G)return"0 B";let z=G/1024;if(z<1024)return z.toFixed(1)+" KB";let C=z/1024;if(C<1024)return C.toFixed(1)+" MB";return(C/1024).toFixed(2)+" GB"}function j(G){return document.getElementById(G)}function q(G){for(let C of G)Z.push(C);if(Z.length>400)Z=Z.slice(-400);let z=document.getElementById("logbox");if(z)z.textContent=Z.join(`
`),z.scrollTop=z.scrollHeight}async function h(G){let z=await fetch("/api/jobs",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(G)}),C=await z.json();if(!z.ok||!C.id)throw Error(C.error||"无法启动作业");return C.id}async function k(G){return await(await fetch("/api/jobs/"+G,{cache:"no-store"})).json()}async function Y(G,z){let C=await h(G),K=0,F=0;for(;;){let H=await k(C);for(;K<H.events.length;K++)z?.(H.events[K]);if(H.text.length>F)q(H.text.slice(F)),F=H.text.length;if(H.done)return H;await new Promise((M)=>window.setTimeout(M,400))}}function U(G,z){for(let C=G.length-1;C>=0;C--)if(G[C].event===z)return G[C];return}async function V(G){let z=G.value.trim(),C=async()=>{let F=await(await fetch("/api/ls?path="+encodeURIComponent(z),{cache:"no-store"})).json();z=F.path,O.hidden=!1,O.innerHTML=`
      <div class="box">
        <div class="row"><strong>选择目录</strong><span class="note" style="flex:1;overflow:hidden;text-overflow:ellipsis">${N(F.path)}</span></div>
        <div class="row">
          <button class="btn" id="pk-up" ${F.parent?"":"disabled"}>上级</button>
          <button class="btn primary" id="pk-choose">选择此目录</button>
          <button class="btn" id="pk-cancel">取消</button>
        </div>
        <div class="dirs">${F.exists?F.dirs.length?F.dirs.map((H)=>`<div data-d="${N(H)}">\uD83D\uDCC1 ${N(H)}</div>`).join(""):'<div class="note" style="padding:8px 10px">没有子目录</div>':'<div class="note" style="padding:8px 10px">目录不存在</div>'}</div>
      </div>`,O.querySelectorAll(".dirs div[data-d]").forEach((H)=>{H.addEventListener("click",()=>{z=(z.endsWith("/")?z:z+"/")+H.dataset.d,C()})}),j("pk-up").addEventListener("click",()=>{z=F.parent,C()}),j("pk-choose").addEventListener("click",()=>{G.value=F.path,O.hidden=!0}),j("pk-cancel").addEventListener("click",()=>{O.hidden=!0})};await C()}function f(){J.innerHTML=`
    <section class="tab" id="tab-overview">
      <div class="card">
        <h2>概览</h2>
        <div class="row">
          <label>相册（留空 = 全部）</label><input type="text" id="ov-album" placeholder="相册名">
          <button class="btn primary" id="ov-run">加载概览</button>
        </div>
        <div id="ov-out" class="note">读取相册中的视频数量、大小和年份分布。</div>
      </div>
    </section>

    <section class="tab" id="tab-export" hidden>
      <div class="card">
        <h2>导出到目录</h2>
        <div class="row">
          <input type="text" class="grow" id="ex-dir" placeholder="输出目录，例如 /Volumes/MyDrive/VideoBackup">
          <button class="btn" id="ex-browse">浏览…</button>
        </div>
        <div class="row">
          <label>相册</label><input type="text" id="ex-album" placeholder="留空 = 全部" style="width:120px">
          <label>从</label><input type="date" id="ex-from">
          <label>到</label><input type="date" id="ex-to">
          <label>排除最近</label><input type="number" id="ex-exclude" min="0" value="0" style="width:64px"><label>天</label>
        </div>
        <div class="row">
          <label><input type="checkbox" id="ex-fav"> 仅收藏</label>
          <label>数量上限</label><input type="number" id="ex-limit" min="0" value="0" style="width:70px">
          <label>版本</label><select id="ex-version"><option value="current">当前版本（默认）</option><option value="original">始终原片</option></select>
          <label><input type="checkbox" id="ex-nodedup"> 忽略已有清单（--no-dedup）</label>
          <button class="btn primary" id="ex-run">开始导出</button>
        </div>
        <div class="note">导出会把拍摄日期写进文件属性，并追加到目录里的 manifest.jsonl。可随时中断、重新运行同一命令自动续传。</div>
      </div>
      <div class="card">
        <h2>进度</h2>
        <div class="progress"><i id="ex-bar"></i></div>
        <div id="ex-status" class="note">尚未开始。</div>
        <div id="ex-list" class="list"></div>
      </div>
    </section>

    <section class="tab" id="tab-restore" hidden>
      <div class="card">
        <h2>从导出目录恢复</h2>
        <div class="row">
          <input type="text" class="grow" id="rs-dir" placeholder="导出目录（含 manifest.jsonl）">
          <button class="btn" id="rs-browse">浏览…</button>
        </div>
        <div class="row">
          <label>相册覆盖</label><input type="text" id="rs-album" placeholder="留空 = 按清单" style="width:150px">
          <label>数量上限</label><input type="number" id="rs-limit" min="0" value="0" style="width:70px">
          <button class="btn" id="rs-preview">预览导入</button>
          <button class="btn primary" id="rs-run">开始导入</button>
          <button class="btn" id="rs-verify">校验日期</button>
        </div>
        <div class="note">导入按清单把日期、收藏、位置、相册写回相册（不依赖文件内嵌元数据）。已导入过的会跳过，可重复执行续传。</div>
      </div>
      <div class="card">
        <h2>进度</h2>
        <div class="progress"><i id="rs-bar"></i></div>
        <div id="rs-status" class="note">尚未开始。</div>
        <div id="rs-list" class="list"></div>
      </div>
    </section>

    <section class="tab" id="tab-purge" hidden>
      <div class="card">
        <h2>从相册清理已导出视频（释放 iCloud 空间）</h2>
        <div class="row">
          <input type="text" class="grow" id="pg-dir" placeholder="导出目录（含 manifest.jsonl）">
          <button class="btn" id="pg-browse">浏览…</button>
        </div>
        <div class="row">
          <label>数量上限</label><input type="number" id="pg-limit" min="0" value="0" style="width:70px">
          <label><input type="checkbox" id="pg-shared"> 连 iCloud 共享图库一起删除（--include-shared）</label>
          <button class="btn primary" id="pg-preview">预览清理</button>
          <button class="btn danger" id="pg-confirm" disabled>确认删除</button>
        </div>
        <div class="warnbox">安全设计：只按清单 localIdentifier 精确匹配并再一次校验是视频；默认跳过 iCloud 共享图库；默认仅预览，必须点两次才删除；删除后进入相册「最近删除」，30 天内可恢复。</div>
        <div id="pg-out" class="note"></div>
      </div>
      <div class="card">
        <h2>进度</h2>
        <div class="progress"><i id="pg-bar"></i></div>
        <div id="pg-status" class="note">尚未开始。</div>
      </div>
    </section>

    <div class="card">
      <div class="row"><h2 style="flex:1">运行日志</h2><button class="btn" id="log-clear">清空</button></div>
      <pre class="log" id="logbox"></pre>
    </div>
  `,document.querySelectorAll("nav button").forEach((G)=>{G.addEventListener("click",()=>{L=G.dataset.tab,document.querySelectorAll("nav button").forEach((z)=>z.classList.toggle("active",z===G)),["overview","export","restore","purge"].forEach((z)=>{j("tab-"+z).hidden=z!==L})})}),j("log-clear").addEventListener("click",()=>{Z=[],q([])}),B(),x(),b(),g()}function D(G){let z=new Date(G);if(Number.isNaN(z.getTime()))return G;let C=(K)=>String(K).padStart(2,"0");return z.getFullYear()+"-"+C(z.getMonth()+1)+"-"+C(z.getDate())+" "+C(z.getHours())+":"+C(z.getMinutes())}function X(G,z){return'<div class="stat"><div class="k">'+N(G)+'</div><div class="v">'+N(z)+"</div></div>"}function B(){j("ov-run").addEventListener("click",async()=>{let G=j("ov-album").value.trim();j("ov-out").innerHTML='<span class="note">正在读取相册…</span>';try{let z=await Y({command:"list",album:G}),C=U(z.events,"list");if(!C){let A=U(z.events,"error");j("ov-out").innerHTML='<span class="err">'+N(A&&A.message?A.message:"读取失败")+"</span>";return}let K=C.years||[],F=Math.max(1,...K.map((A)=>A.bytes)),H=C.minDate?D(String(C.minDate))+" ~ "+D(String(C.maxDate)):"—",M='<div class="stats">'+X("视频总数",String(C.total)+" 个")+X("总大小",_(Number(C.bytes||0)))+X("总时长",Math.round(Number(C.seconds||0)/60)+" 分钟")+X("拍摄范围",H)+"</div>";if(Number(C.orphans||0)>0)M+='<div class="note">其中 '+N(C.orphans)+" 个不在任何个人相册中（仍会全部导出）</div>";M+='<div class="list">';for(let A of K){let Q=Math.round(A.bytes/F*100);M+='<div class="year"><span class="mono" style="width:46px">'+N(A.year)+'</span><span class="bar"><i style="width:'+Q+'%"></i></span><span class="mono" style="width:160px;text-align:right">'+N(A.count)+" 个 · "+N(_(A.bytes))+"</span></div>"}M+="</div>",j("ov-out").innerHTML=M}catch(z){j("ov-out").innerHTML='<span class="err">'+N(z.message)+"</span>"}})}function R(G,z,C,K){let F=document.createElement("div");F.className="item";let H=z==="ok"?"✓":z==="mismatch"?"⚠":"✗",M=z==="ok"?"st-ok":z==="mismatch"?"st-mismatch":"st-fail";F.innerHTML='<span class="'+M+'">'+H+'</span><span style="flex:1">'+N(C)+'</span><span class="note">'+N(K)+"</span>",G.appendChild(F),G.scrollTop=G.scrollHeight}var P=!1;function x(){j("ex-browse").addEventListener("click",()=>void V(j("ex-dir"))),j("ex-run").addEventListener("click",async()=>{if(P)return;let G=j("ex-dir").value.trim();if(!G){j("ex-status").innerHTML='<span class="err">请先填写输出目录</span>';return}P=!0,j("ex-run").disabled=!0;let z=j("ex-list");z.innerHTML="",j("ex-bar").style.width="0%";let C=0,K=0,F=0,H=0,M=(A)=>{if(A.event==="exportPlan")H=Number(A.pending||0),j("ex-status").textContent="共 "+A.targets+" 个匹配，已导出 "+A.skipped+" 个，本次待导出 "+A.pending+" 个";else if(A.event==="item"){let Q=A.status==="ok";if(Q)C++,F+=Number(A.size||0);else K++;let S=C+K;j("ex-bar").style.width=H?Math.min(100,Math.round(S/H*100))+"%":"0%",j("ex-status").textContent="进行中：成功 "+C+" 个，失败 "+K+" 个，已导出 "+_(F)+"（"+S+"/"+H+"）",R(z,Q?"ok":"fail",String(A.file),Q?_(Number(A.size||0)):String(A.error||""))}else if(A.event==="batchDone")j("ex-status").textContent="本批 "+A.exported+" 个完成，自动继续下一批…"};try{for(let A=0;A<50;A++){let Q={command:"export",dir:G,album:j("ex-album").value.trim(),from:j("ex-from").value,to:j("ex-to").value,excludeDays:Number(j("ex-exclude").value)||0,favorites:j("ex-fav").checked,limit:Number(j("ex-limit").value)||0,version:j("ex-version").value,noDedup:j("ex-nodedup").checked},S=await Y(Q,M),W=U(S.events,"exportSummary");if(W&&W.restart)continue;if(W)j("ex-status").textContent="导出完成：成功 "+W.ok+" 个，失败 "+W.failed+" 个，共 "+_(Number(W.bytes||0))+"，耗时 "+W.seconds+" 秒",j("ex-bar").style.width="100%";else{let I=U(S.events,"error");j("ex-status").innerHTML='<span class="err">'+N(I&&I.message?I.message:"导出失败")+"</span>"}break}}catch(A){j("ex-status").innerHTML='<span class="err">'+N(A.message)+"</span>"}P=!1,j("ex-run").disabled=!1})}var w=!1;function b(){j("rs-browse").addEventListener("click",()=>void V(j("rs-dir")));let G=()=>j("rs-dir").value.trim(),z=()=>j("rs-album").value.trim(),C=()=>Number(j("rs-limit").value)||0;j("rs-preview").addEventListener("click",async()=>{let K=G();if(!K){j("rs-status").innerHTML='<span class="err">请先填写导出目录</span>';return}let F=j("rs-list");F.innerHTML="",j("rs-status").textContent="读取清单…";let H=await Y({command:"import",dir:K,album:z(),dryRun:!0,limit:C()}),M=U(H.events,"importPlan");for(let A of H.events)if(A.event==="importPreviewItem"){let Q=Array.isArray(A.albums)&&A.albums.length?" → "+A.albums.join("、"):"";R(F,"ok",String(A.file),String(A.date)+Q)}if(M)j("rs-status").textContent="清单共 "+M.total+" 个，已导入 "+M.already+" 个，本次待导入 "+M.pending+" 个（预览，未实际导入）";else{let A=U(H.events,"error");j("rs-status").innerHTML='<span class="err">'+N(A&&A.message?A.message:"预览失败")+"</span>"}}),j("rs-run").addEventListener("click",async()=>{if(w)return;let K=G();if(!K){j("rs-status").innerHTML='<span class="err">请先填写导出目录</span>';return}w=!0,j("rs-run").disabled=!0;let F=j("rs-list");F.innerHTML="",j("rs-bar").style.width="0%";let H=0,M=0,A=await Y({command:"import",dir:K,album:z(),dryRun:!1,limit:C()},(S)=>{if(S.event==="importPlan")H=Number(S.pending||0),j("rs-status").textContent="本次待导入 "+H+" 个";else if(S.event==="item"){M++,j("rs-bar").style.width=H?Math.min(100,Math.round(M/H*100))+"%":"0%";let W=String(S.status||"fail");R(F,W,String(S.file),W==="ok"?"日期已恢复":String(S.error||S.shown||""))}}),Q=U(A.events,"importSummary");if(Q)j("rs-status").textContent="导入完成：成功 "+Q.ok+" 个，日期异常 "+Q.mismatch+" 个，失败 "+Q.failed+" 个，耗时 "+Q.seconds+" 秒",j("rs-bar").style.width="100%";else{let S=U(A.events,"error");j("rs-status").innerHTML='<span class="err">'+N(S&&S.message?S.message:"导入失败")+"</span>"}w=!1,j("rs-run").disabled=!1}),j("rs-verify").addEventListener("click",async()=>{let K=G();if(!K){j("rs-status").innerHTML='<span class="err">请先填写导出目录</span>';return}let F=j("rs-list");F.innerHTML="",j("rs-status").textContent="正在核对日期…";let H=await Y({command:"verify",dir:K});for(let A of H.events)if(A.event==="verifyItem"){let Q=String(A.status||"bad");R(F,Q,String(A.file),Q==="ok"?"日期正确":"期望 "+D(String(A.expected))+" / 实际 "+String(A.shownText||(A.shown?D(String(A.shown)):"已删除")))}let M=U(H.events,"verifySummary");if(M)j("rs-status").textContent="核对完成："+M.checked+" 个中日期正确 "+M.good+" 个，异常 "+M.bad+" 个";else{let A=U(H.events,"error");j("rs-status").innerHTML='<span class="err">'+N(A&&A.message?A.message:"核对失败")+"</span>"}})}var T=!1;function g(){j("pg-browse").addEventListener("click",()=>void V(j("pg-dir")));let G=j("pg-confirm"),z=(C)=>({command:"purge",dir:j("pg-dir").value.trim(),limit:Number(j("pg-limit").value)||0,includeShared:j("pg-shared").checked,confirm:C});j("pg-preview").addEventListener("click",async()=>{let C=z(!1);if(!C.dir){j("pg-out").innerHTML='<span class="err">请先填写导出目录</span>';return}G.disabled=!0,j("pg-out").innerHTML="",j("pg-status").textContent="正在统计…";let K=await Y(C),F=U(K.events,"purgePreview");if(!F){let H=U(K.events,"error");j("pg-status").innerHTML='<span class="err">'+N(H&&H.message?H.message:"预览失败")+"</span>";return}j("pg-status").textContent="预览完成（尚未删除）",j("pg-out").innerHTML='<div class="stats">'+X("将删除",String(F.deleteCount)+" 个")+X("总大小",_(Number(F.deleteBytes||0)))+X("共享图库已跳过",String(F.sharedCount)+" 个")+X("相册中已不存在",String(F.notFound)+" 个")+"</div>"+'<div class="note">拍摄时间范围：'+N(F.dateRange||"—")+"。确认后删除进入相册「最近删除」，30 天内可恢复；需在相册 App 清空「最近删除」才会真正释放 iCloud 空间。</div>",G.disabled=Number(F.deleteCount||0)===0}),G.addEventListener("click",async()=>{if(T)return;T=!0,G.disabled=!0,j("pg-bar").style.width="0%";let C=await Y(z(!0),(F)=>{if(F.event==="purgeProgress"){let H=Number(F.total?Math.round(Number(F.deleted)/Number(F.total)*100):0);j("pg-bar").style.width=H+"%",j("pg-status").textContent="已删除 "+F.deleted+"/"+F.total+" 个…"}else if(F.event==="purgeError")j("pg-status").innerHTML='<span class="err">'+N(String(F.error||"删除失败"))+"</span>"}),K=U(C.events,"purgeSummary");if(K)j("pg-status").textContent="删除完成："+K.deleted+"/"+K.total+" 个已进入「最近删除」，耗时 "+K.seconds+" 秒。下一步：打开相册 App → 最近删除 → 清空。",j("pg-bar").style.width="100%";else{let F=U(C.events,"error");if(F)j("pg-status").innerHTML='<span class="err">'+N(F.message||"删除失败")+"</span>"}T=!1})}f();
