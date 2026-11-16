/* Offline canonical demo capture; Omarchy through omarchy-heavy only. */
require('./capture-parity.cjs').run('smart-comfort').catch(e=>{console.error(e);process.exitCode=1;});
