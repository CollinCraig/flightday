/* First script: remove OAuth callback material before loading the application. Memory only. */
(function(){
 'use strict';
 if(!/^\/flightday\/(?:index\.html)?$/.test(location.pathname)||window.OmarchyNative||window.FlightDaySetup)return;
 const url=new URL(location.href);
 if(!['code','state','error'].some(key=>url.searchParams.has(key)))return;
 window.FlightDayBrowserEntry={callbackHref:url.href};
 history.replaceState(null,'',url.origin+'/flightday/');
})();
