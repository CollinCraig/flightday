/* Offline canonical demo capture; Omarchy through omarchy-heavy only. */
require('./capture-parity.cjs').run('time-format').catch(e=>{console.error(e);process.exitCode=1;});
