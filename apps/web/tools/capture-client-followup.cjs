/* Offline canonical demo capture; Omarchy through omarchy-heavy only. */
require('./capture-parity.cjs').run('client-followup').catch(e=>{console.error(e);process.exitCode=1;});
