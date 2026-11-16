/* Offline canonical demo capture; Omarchy through omarchy-heavy only. */
require('./capture-parity.cjs').run('rename').catch(e=>{console.error(e);process.exitCode=1;});
