// Fixture-only 8:50 AM countdown -> 9:00 AM EST wake, using the production controller.
const assert=require('node:assert/strict'),{screen,launch}=require('./test-wake.cjs');
const s=screen({now:Date.parse('2026-11-15T08:50:00-05:00')});
try{const at=Date.parse('2026-11-15T09:00:00-05:00');s.model.time='09:00';s.model.target={at,time:'09:00',on:true,crew:'both'};s.model.master=true;s.model.enabled=true;launch(s,{launch_at:new Date(at).toISOString(),alarm_id:'demo-0900',crew:'both'});assert(s.A.seq);s.clock.tick(599000);assert(s.A.seq);assert(s.O.wake.now()<at);s.clock.tick(1000);assert.equal(s.O.wake.now(),at);assert(s.A.seq?.go||s.A.brief);console.log('PASS 8:50 AM countdown reaches 9:00 AM EST wake, Both armed');}finally{s.stop();}
