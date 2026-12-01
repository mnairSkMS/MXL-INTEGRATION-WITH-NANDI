// Used by rehearse.sh, run inside the OpenLive container: one controller connection, audio-follows-video on for both inputs, then a
// CUT or (every third time) a one-second fade, alternately to video_in_1 and video_in_0, every EVERY seconds for DUR seconds.
const dur = Number(process.env.DUR || 1800) * 1000;
const every = Number(process.env.EVERY || 20) * 1000;
const ws = new WebSocket(`ws://127.0.0.1:3000/ws/productions/${process.env.PROD}/controller`);
const log = (s) => console.log(`${new Date().toISOString().slice(11, 19)} ${s}`);
let n = 0, started = false, acks = 0, rejects = 0;
ws.onmessage = (e) => {
  const m = JSON.parse(e.data);
  if (m.type === 'SNAPSHOT_END' && !started) {
    started = true; log('connected');
    for (const i of ['video_in_0', 'video_in_1']) ws.send(JSON.stringify({ type: 'AFV_SET', mixerInput: i, enabled: true, cmdId: 'afv' + i }));
    const t = setInterval(() => {
      n++;
      const to = n % 2 ? 'video_in_1' : 'video_in_0';
      const msg = n % 3 === 0
        ? { type: 'TRANSITION', mixerInput: to, transitionType: 'fade', durationMs: 1000, cmdId: 'x' + n }
        : { type: 'CUT', mixerInput: to, cmdId: 'x' + n };
      ws.send(JSON.stringify(msg));
    }, every);
    setTimeout(() => { clearInterval(t); log(`done: ${n} switches, ${acks} executed, ${rejects} rejected`); ws.close(); process.exit(0); }, dur);
  } else if (m.type === 'ACK' && m.phase === 'executed' && String(m.cmdId).startsWith('x')) acks++;
  else if (['SWITCH_REJECTED', 'ERROR'].includes(m.type)) { rejects++; log(`${m.type} ${JSON.stringify(m).slice(0, 160)}`); }
};
ws.onclose = () => log('socket closed');
ws.onerror = () => { log('error'); process.exit(2); };
