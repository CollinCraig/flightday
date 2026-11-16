/* Public captures use the canonical demo. Recorded-house preservation uses the Node gates. */
require('./capture-parity.cjs').run('roles').catch(e=>{console.error(e);process.exitCode=1;});
