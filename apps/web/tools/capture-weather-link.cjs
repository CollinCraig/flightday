/* Offline canonical demo capture; Omarchy through omarchy-heavy only. */
require('./capture-parity.cjs').run('weather-link').catch(e=>{console.error(e);process.exitCode=1;});
