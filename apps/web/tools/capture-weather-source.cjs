/* Offline canonical demo capture; Omarchy through omarchy-heavy only. */
require('./capture-parity.cjs').run('weather-source').catch(e=>{console.error(e);process.exitCode=1;});
