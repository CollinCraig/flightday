/* Offline canonical demo capture; Omarchy through omarchy-heavy only. */
require('./capture-parity.cjs').run('weather-order').catch(e=>{console.error(e);process.exitCode=1;});
