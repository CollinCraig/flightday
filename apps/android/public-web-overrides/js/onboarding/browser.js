/* HA-hosted browser session. OAuth credentials live only in this tab's memory. */
(function () {
  'use strict';
  const O = window.OW, STATE = 'flightday.browser.oauth.v1';
  const fail = code => Object.assign(new Error(code), {code});
  function returnPath(value) {
    if (typeof value !== 'string' || !/^\/flightday\/pair\?screen_id=scr_[a-zA-Z0-9_-]{4,12}$/.test(value)) throw fail('invalid_callback');
    return value;
  }
  function intent(params) {
    if (!params.has('setup')) return {setup:false};
    if (params.getAll('setup').length !== 1 || params.get('setup') !== '1' || params.getAll('return_to').length !== 1) throw fail('invalid_callback');
    return {setup:true, returnTo:returnPath(params.get('return_to'))};
  }
  class BrowserSession {
    constructor(options = {}) {
      this.location = options.location || location;
      this.callbackHref=options.location?null:window.FlightDayBrowserEntry?.callbackHref;
      if(!options.location)delete window.FlightDayBrowserEntry;
      this.history = options.history || history;
      this.storage = options.storage || sessionStorage;
      this.fetch = options.fetch || ((...args) => fetch(...args));
      this.navigate = options.navigate || (url => location.assign(url));
      this.origin = new URL(this.location.href).origin;
      this.clientId = this.origin + '/';
      this.redirect = this.origin + '/flightday/';
      this.token = ''; this.refreshToken = ''; this.intent = {setup:false};
    }
    random() { return Array.from(crypto.getRandomValues(new Uint8Array(32)), n => n.toString(16).padStart(2,'0')).join(''); }
    authorize(next = this.intent) {
      next = next?.setup ? {setup:true,returnTo:returnPath(next.returnTo)} : {setup:false};
      const state = this.random();
      const timer=O.params?.get('onboarding_timer')==='1', progress={};
      if(timer){const flow=O.onboarding?.flow;if(flow){Object.assign(progress,flow.timings);progress['S'+flow.step]=(progress['S'+flow.step]||0)+performance.now()-flow.entered;}}
      try { this.storage.setItem(STATE, JSON.stringify({state, at:Date.now(), origin:this.origin, intent:next, timer, progress})); }
      catch (_) { throw fail('session_unavailable'); }
      const url = new URL('/auth/authorize', this.origin);
      url.search = new URLSearchParams({client_id:this.clientId, redirect_uri:this.redirect, state}).toString();
      this.navigate(url.href);
    }
    async resume() {
      if(window.FlightDayHaURL?.enabled())window.FlightDayHaURL.select(this.origin);
      const params = new URL(this.callbackHref||this.location.href).searchParams;
      this.callbackHref=null;
      const callback = params.has('code') || params.has('state') || params.has('error');
      if (!callback) { this.intent = intent(params); return false; }
      // Remove callback material before validation, token exchange or any error UI.
      this.history.replaceState(null, '', this.redirect);
      for(const key of ['code','state','error','error_description'])O.params?.delete(key);
      let record;
      try { const raw = this.storage.getItem(STATE); this.storage.removeItem(STATE); record = JSON.parse(raw); }
      catch (_) { throw fail('invalid_callback'); }
      if (!record || record.origin !== this.origin || !/^[a-f0-9]{64}$/.test(record.state) || params.getAll('state').length !== 1 || record.state !== params.get('state') || !Number.isFinite(record.at) || Date.now()-record.at < 0 || Date.now()-record.at > 600000) throw fail('invalid_callback');
      this.intent = record.intent?.setup ? {setup:true, returnTo:returnPath(record.intent.returnTo)} : {setup:false};
      if(record.timer===true){
        O.params?.set('onboarding_timer','1');this.timings={};
        for(const [key,value]of Object.entries(record.progress||{}))if(/^S[1-8]$/.test(key)&&Number.isFinite(value)&&value>=0&&value<86400000)this.timings[key]=value;
        this.timings.S3=(this.timings.S3||0)+Date.now()-record.at;
      }
      if (params.has('error')) throw fail('cancelled');
      if (params.getAll('code').length !== 1 || !params.get('code')) throw fail('invalid_callback');
      await this.exchange({grant_type:'authorization_code', code:params.get('code')});
      return true;
    }
    async exchange(grant) {
      const response = await this.fetch(this.origin + '/auth/token', {
        method:'POST', headers:{'Content-Type':'application/x-www-form-urlencoded'},
        credentials:'omit', redirect:'error', signal:AbortSignal.timeout(10000),
        body:new URLSearchParams({...grant, client_id:this.clientId})
      });
      if (!response.ok) throw fail('not_signed_in');
      const value = await response.json();
      if (typeof value.access_token !== 'string' || !value.access_token || !Number.isFinite(value.expires_in) || value.expires_in <= 0 || value.expires_in > 86400 || (grant.grant_type === 'authorization_code' && (typeof value.refresh_token !== 'string' || !value.refresh_token))) throw fail('not_signed_in');
      this.token = value.access_token;
      if (value.refresh_token) this.refreshToken = value.refresh_token;
      clearTimeout(this.timer);
      this.timer = setTimeout(() => this.refresh().catch(() => { this.clear(); this.onExpired?.(); }), Math.max(1000, (value.expires_in-60)*1000));
      this.onToken?.();
    }
    async refresh() {
      if (!this.refreshToken) throw fail('not_signed_in');
      if (!this.refreshing) this.refreshing = this.exchange({grant_type:'refresh_token', refresh_token:this.refreshToken}).finally(() => {this.refreshing=null;});
      return this.refreshing;
    }
    clear() { clearTimeout(this.timer); this.token=''; this.refreshToken=''; }
    finish() {
      if (!this.intent.setup) return;
      this.navigate(this.origin + returnPath(this.intent.returnTo));
    }
  }
  const B = O.onboardingBrowser = {BrowserSession, returnPath, intent};
  B.active = /^\/flightday\/(?:index\.html)?$/.test(location.pathname) && !window.OmarchyNative && !window.FlightDaySetup && !O.demo?.active && !O.isDream;
  if (!B.active) return;
  const session = B.session = new BrowserSession();
  const get = O.config.get.bind(O.config), set = O.config.set.bind(O.config);
  O.config.get = path => path === 'ha.token' ? session.token : path === 'ha.url' ? session.origin : path === 'ha' ? {...get('ha'), url:session.origin, token:session.token} : get(path);
  O.config.set = (path, value) => {
    if (path === 'ha.token') { session.token=String(value||''); return; }
    if (path === 'ha.url' && value !== session.origin) throw fail('invalid_address');
    if (path === 'ha') {
      if (value.url && value.url !== session.origin) throw fail('invalid_address');
      if (value.token) session.token=String(value.token);
      value={...value,url:session.origin,token:''};
    }
    return set(path,value);
  };
  // This delivery never attempts to import the private house envelope.
  O.model.load = () => Promise.resolve();
  B.ready = session.resume().then(callback => ({callback}), error => ({error}));
  function expired() {
    const provider=O.data?.provider;provider?.stop();if(provider)provider.connectionCredential=null;
    const current=O.onboarding.flow;
    if(current?.el?.isConnected){current.showError({code:'session_expired'});return;}
    const box=document.createElement('section');box.className='modal';
    box.innerHTML='<div class="ob-page"><h1>Sign in again</h1><p role="alert">Your Home Assistant session ended.</p><button data-focus>Sign in with Home Assistant</button></div>';
    box.querySelector('button').onclick=()=>session.authorize({setup:false});
    document.body.append(box);box.querySelector('button').focus();
  }
  session.onExpired=expired;
  session.onToken=()=>{const provider=O.data?.provider;if(provider?.name==='ha'&&provider.base===session.origin&&!provider.closed)provider.reconnectCredential(session.token);};
  function clientId() {
    let id=get('browser.clientId');
    if(typeof id!=='string'||!/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/.test(id)){
      const hex=session.random().slice(0,32).split('');hex[12]='4';hex[16]=((parseInt(hex[16],16)&3)|8).toString(16);
      id=[hex.slice(0,8).join(''),hex.slice(8,12).join(''),hex.slice(12,16).join(''),hex.slice(16,20).join(''),hex.slice(20).join('')].join('-');set('browser.clientId',id);
    }
    return id;
  }
  async function authenticated(flow) {
    flow.t.url=session.origin;
    await flow.t.connect(session.token);
    flow.authenticated=true;
    set('provider','ha');
    let info;
    try{info=await flow.t.request({type:'flightday/info'});}
    catch(error){if(!flow.hostedSetup&&['unknown_command','not_found'].includes(error.code))return flow.connected();throw error;}
    if(info.contract!==3)throw fail('too_old');
    if(flow.hostedSetup){
      if(info.principal!=='admin')throw fail('not_admin');
      flow.info=info;flow.admin=true;flow.model=await flow.t.request({type:'flightday/model'});
      O.model.accept(flow.model);flow.initialFirst=flow.model.setup_complete===false;
      flow.go(flow.initialFirst?6:8);return;
    }
    if(info.principal==='admin'||info.principal==='user'){
      let result;
      try {result=await flow.t.request({type:'flightday/screen/register',client_id:clientId(),name:get('screen.name')||'Browser',kind:'browser',platform:'web',app_version:'2.0.0'});}
      catch(e){if(['unknown_command','not_found'].includes(e.code))throw fail('screen_registration_unavailable');throw e;}
      if(!result?.screen?.id)throw fail('screen_registration_unavailable');
      flow.screen=result.screen;set('screen.id',result.screen.id);
    }
    await flow.connected();
  }
  B.authenticated=authenticated;
  const originalAct=O.onboarding.Flow.prototype.act, originalRender=O.onboarding.Flow.prototype.render;
  O.onboarding.Flow.prototype.act=function(id){
    if(!this.hosted)return originalAct.call(this,id);
    if(id==='connect'||id==='oauth')return this.safely(()=>session.authorize(session.intent));
    if(id==='home'&&this.hostedSetup){
      if(!this.admin||this.model?.setup_complete!==true){this.showError({code:'not_admin'});return;}
      this.stop();this.t.close();session.clear();session.finish();return;
    }
    return originalAct.call(this,id);
  };
  O.onboarding.Flow.prototype.render=function(){
    originalRender.call(this);
    if(!this.hosted||!this.el)return;
    if(this.step===3){
      const page=this.el.querySelector('.ob-page');
      // Same-host browser auth has no manual instance or native pairing choice.
      for(const button of page.querySelectorAll('[data-ob=other],[data-ob=pair]'))button.remove();
    }
    if(this.hostedSetup&&this.step===8){
      const preview=this.el.querySelector('[data-ob=preview]');
      if(preview){preview.nextElementSibling?.remove();preview.remove();}
      const home=this.el.querySelector('[data-ob=home]');
      home.textContent='Return to your screen';home.focus();
    }
  };
  O.onboarding.start=async()=>{
    const resumed=await B.ready, flow=O.onboarding.flow=new O.onboarding.Flow();
    flow.hosted=true;flow.standalone=false;flow.hostedSetup=session.intent.setup;flow.step=resumed.callback||flow.hostedSetup||resumed.error?3:1;
    if(session.timings)flow.timings={...session.timings};
    flow.t.url=session.origin;flow.signedAsPerson=false;flow.oauthMode=true;
    const done=flow.mount();
    if(resumed.error){flow.showError(resumed.error);return done;}
    if(resumed.callback){
      try{await authenticated(flow);}catch(error){flow.go(3);flow.showError(error);}
    }
    return done;
  };
})();
