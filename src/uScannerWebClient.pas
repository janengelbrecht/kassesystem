{ ==============================================================================
  uScannerWebClient.pas — Indlejret HTML5/JS mobil-webklient til mobilscanneren
  SRS-POS-LZR-2026-V1.3 · [FR-NET-001] · under-unit til uScannerServer ([ARK-MOD-001])

  Siden serveres af TScannerServer på GET / og virker offline på lokalt Wi-Fi/
  hotspot uden CDN eller eksterne biblioteker:
  - Parring: telefonen åbner parrings-QR'ens URL (?pair=<engangstoken>), siden
    veksler tokenet til et sessionstoken via POST /api/pair og fjerner det fra
    adresselinjen. Sessionstokenet sendes som "Authorization: Bearer ...".
  - Kamerascanning (1D/2D) med browserens BarcodeDetector (QR, Code-128, EAN)
    hvert 250 ms og 1,5 sek. anti-dublet debounce pr. kode.
  - Fallback uden BarcodeDetector (fx iOS Safari): "Tag foto af kode" uploader
    billedet til POST /api/scanimage, som afkodes af kassens egen Pascal-dekoder;
    samt manuel indtastning.
  - Lyd (WebAudio), vibration og farvet statuslinje som feedback; HTTP 401
    vises som "Session udløbet – scan parrings-QR igen".
  JavaScript bruger udelukkende dobbelte anførselstegn, så Pascal-strengene
  ikke behøver escaping.
  ============================================================================== }
unit uScannerWebClient;

{$mode objfpc}{$H+}

interface

{ Returnerer den komplette HTML-side (UTF-8). }
function ScannerClientHTML: String;

implementation

function ScannerClientHTML: String;
begin
  Result :=
    '<!DOCTYPE html><html lang="da"><head><meta charset="utf-8">' + LineEnding +
    '<meta name="viewport" content="width=device-width,initial-scale=1">' + LineEnding +
    '<title>Mobilscanner</title><style>' + LineEnding +
    'body{font-family:system-ui,sans-serif;margin:0;background:#111;color:#eee}' + LineEnding +
    'header{padding:12px 16px;background:#1b5e20;font-weight:600;font-size:18px}' + LineEnding +
    '#st{padding:10px 16px;min-height:1.4em;font-size:18px}' + LineEnding +
    'video{width:100%;max-height:55vh;background:#000;object-fit:cover}' + LineEnding +
    '.row{display:flex;gap:8px;padding:8px 16px}' + LineEnding +
    'input,button{font-size:18px;padding:12px;border-radius:8px;border:0;min-height:48px}' + LineEnding +
    'input{flex:1;min-width:0}button{background:#2e7d32;color:#fff}' + LineEnding +
    '#log{padding:0 16px;font-size:14px;opacity:.8}.ok{background:#2e7d32}.err{background:#b71c1c}' + LineEnding +
    '</style></head><body>' + LineEnding +
    '<header>Mobilscanner &middot; <span id="term">kasse</span></header>' + LineEnding +
    '<div id="st">Forbinder&hellip;</div><video id="v" playsinline muted></video>' + LineEnding +
    '<div class="row"><input id="code" placeholder="Indtast eller scan kode" autocomplete="off">' + LineEnding +
    '<button id="send">Send</button></div>' + LineEnding +
    '<div class="row"><button id="photo" type="button" style="flex:1">Tag foto af kode</button>' + LineEnding +
    '<input id="file" type="file" accept="image/*" capture="environment" hidden></div>' + LineEnding +
    '<div id="log"></div><script>' + LineEnding +
    'var tok=sessionStorage.getItem("posTok")||"",last="",lastT=0,busy=false;' + LineEnding +
    'function $(i){return document.getElementById(i);}' + LineEnding +
    'function st(t,c){$("st").textContent=t;$("st").className=c||"";}' + LineEnding +
    'function log(t){var d=document.createElement("div");d.textContent=t;$("log").prepend(d);}' + LineEnding +
    'function beep(ok){try{var a=new(window.AudioContext||window.webkitAudioContext)(),' + LineEnding +
    ' o=a.createOscillator();o.frequency.value=ok?880:220;o.connect(a.destination);' + LineEnding +
    ' o.start();o.stop(a.currentTime+0.12);}catch(e){}' + LineEnding +
    ' if(navigator.vibrate)navigator.vibrate(ok?60:[60,60,60]);}' + LineEnding +
    'function api(p,body,type){return fetch(p,{method:"POST",headers:{"Authorization":"Bearer "+tok,' + LineEnding +
    ' "Content-Type":type||"application/json"},body:body}).then(function(r){' + LineEnding +
    ' return r.json().then(function(j){j.status=r.status;return j;});});}' + LineEnding +
    'function pair(){var p=new URLSearchParams(location.search).get("pair");' + LineEnding +
    ' if(!p){return tok?Promise.resolve():Promise.reject("Scan parrings-QR på kassen");}' + LineEnding +
    ' return fetch("/api/pair",{method:"POST",headers:{"Content-Type":"application/json"},' + LineEnding +
    ' body:JSON.stringify({pairing_token:p,device:navigator.userAgent.substring(0,60)})})' + LineEnding +
    ' .then(function(r){return r.json().then(function(j){if(r.status!=200)throw j.error||"Parring afvist";' + LineEnding +
    ' tok=j.session_token;sessionStorage.setItem("posTok",tok);' + LineEnding +
    ' history.replaceState(null,"",location.pathname);});});}' + LineEnding +
    'function send(code){code=(code||"").trim();var n=Date.now();if(!code)return;' + LineEnding +
    ' if(code==last&&n-lastT<1500)return;last=code;lastT=n;' + LineEnding +
    ' api("/api/scan",JSON.stringify({code:code})).then(function(j){' + LineEnding +
    ' if(j.status==401){st("Session udløbet – scan parrings-QR igen","err");beep(false);return;}' + LineEnding +
    ' st("✓ "+code,"ok");beep(true);log(code);}).catch(function(){st("Netværksfejl","err");beep(false);});}' + LineEnding +
    '$("send").onclick=function(){send($("code").value);$("code").value="";};' + LineEnding +
    '$("code").onkeydown=function(e){if(e.key=="Enter")$("send").onclick();};' + LineEnding +
    '$("photo").onclick=function(){$("file").click();};' + LineEnding +
    '$("file").onchange=function(e){var f=e.target.files[0];if(!f)return;st("Afkoder foto…");' + LineEnding +
    ' api("/api/scanimage",f,f.type||"application/octet-stream").then(function(j){' + LineEnding +
    ' if(j.status==200){st("✓ "+j.code,"ok");beep(true);log(j.code);}' + LineEnding +
    ' else{st(j.error||"Ingen kode fundet","err");beep(false);}});e.target.value="";};' + LineEnding +
    'function cam(){if(!("BarcodeDetector" in window)||!navigator.mediaDevices){' + LineEnding +
    ' st("Klar – brug foto eller manuel indtastning");return;}' + LineEnding +
    ' var d=new BarcodeDetector({formats:["qr_code","code_128","ean_13","ean_8"]}),v=$("v");' + LineEnding +
    ' navigator.mediaDevices.getUserMedia({video:{facingMode:"environment"}}).then(function(s){' + LineEnding +
    ' v.srcObject=s;v.play();st("Klar – peg kameraet mod koden");' + LineEnding +
    ' setInterval(function(){if(busy||v.readyState<2)return;busy=true;d.detect(v).then(function(r){' + LineEnding +
    ' busy=false;if(r.length)send(r[0].rawValue);}).catch(function(){busy=false;});},250);})' + LineEnding +
    ' .catch(function(){st("Kamera ikke tilladt – brug foto eller manuel indtastning");});}' + LineEnding +
    'pair().then(function(){return api("/api/status","{}");}).then(function(j){' + LineEnding +
    ' if(j.status==200){$("term").textContent=j.terminal_id+" · "+j.context;cam();}' + LineEnding +
    ' else st("Ikke parret – scan parrings-QR på kassen","err");})' + LineEnding +
    ' .catch(function(e){st(String(e),"err");});' + LineEnding +
    '</script></body></html>' + LineEnding;
end;

end.
