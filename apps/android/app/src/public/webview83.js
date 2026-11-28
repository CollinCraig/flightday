/* Minimum engine: Android System WebView 83 (ES2020). Loaded before all app scripts. */
(function(){
if(!String.prototype.replaceAll)Object.defineProperty(String.prototype,'replaceAll',{value:function(search,replacement){
 if(search instanceof RegExp){if(!search.global)throw new TypeError('global RegExp required');return this.replace(search,replacement);}
 var escaped=String(search).replace(/[.*+?^${}()|[\]\\]/g,'\\$&');return this.replace(new RegExp(escaped,'g'),replacement);
},configurable:true,writable:true});
if(!Object.hasOwn)Object.hasOwn=function(o,k){return Object.prototype.hasOwnProperty.call(o,k);};
if(!Array.prototype.at)Object.defineProperty(Array.prototype,'at',{value:function(i){i=Math.trunc(i)||0;return this[i<0?this.length+i:i];},configurable:true,writable:true});
[Element.prototype,Document.prototype,DocumentFragment.prototype].forEach(function(p){if(!p.replaceChildren)p.replaceChildren=function(){while(this.firstChild)this.removeChild(this.firstChild);this.append.apply(this,arguments);};});
})();
if(!AbortSignal.timeout)AbortSignal.timeout=function(ms){var c=new AbortController();setTimeout(function(){c.abort();},ms);return c.signal;};
