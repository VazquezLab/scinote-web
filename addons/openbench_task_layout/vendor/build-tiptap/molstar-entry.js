// SPDX-License-Identifier: MPL-2.0
// Lazy chunk notes-molstar.js (plan-v35 §2.1): a minimal Mol* viewer without its React UI, loaded only after a click on
// "Load 3D structure". It never fetches anything itself: notes.js downloads the mmCIF text from RCSB and hands it over.
//   window.ObtMolstar.create(host, cifText, style) -> Promise<{ setStyle(style), reset(), dispose(), representations() }>
//   rejects with err.code = 'webgl' when the browser has no usable WebGL.
import { PluginContext } from 'molstar/lib/mol-plugin/context';
import { DefaultPluginSpec } from 'molstar/lib/mol-plugin/spec';

import { PresetStructureRepresentations as R } from 'molstar/lib/mol-plugin-state/builder/structure/representation-preset';
import { Color } from 'molstar/lib/mol-util/color';


const PRESET = { cartoon: R['polymer-and-ligand'], sticks: R['atomic-detail'], surface: R['molecular-surface'] };

async function create(host, text, style) {
  // preflight: without WebGL Mol* would also throw from inside its own async start-up (an uncaught page error)
  const probe = document.createElement('canvas');
  const gl = probe.getContext('webgl2') || probe.getContext('webgl');
  if (!gl) { const e = new Error('WebGL is not available'); e.code = 'webgl'; throw e; }
  gl.getExtension('WEBGL_lose_context')?.loseContext();   // (release the probe's context at once: browsers cap live contexts)
  const plugin = new PluginContext(DefaultPluginSpec());
  let mounted = false;
  try {
    await plugin.init();
    mounted = await plugin.mountAsync(host);
  } catch { mounted = false; }
  if (!mounted || !plugin.canvas3d) {
    try { plugin.dispose(); } catch { /* partly built */ }
    const e = new Error('WebGL is not available'); e.code = 'webgl'; throw e;
  }
  try {
    plugin.canvas3d.setProps({ renderer: { backgroundColor: Color(0xffffff) } });
    const data = await plugin.builders.data.rawData({ data: text, label: 'structure' });
    const traj = await plugin.builders.structure.parseTrajectory(data, 'mmcif');
    await plugin.builders.structure.hierarchy.applyPreset(traj, 'default', { representationPreset: PRESET[style] ? PRESET[style].id : 'auto' });
  } catch (e) { try { plugin.dispose(); } catch { /* gone */ } throw e; }
  const structures = () => plugin.managers.structure.hierarchy.current.structures;
  return {
    async setStyle(s) {
      if (!PRESET[s]) return;
      await plugin.managers.structure.component.applyPreset(structures(), PRESET[s]);
    },
    reset() { plugin.managers.camera.reset(); },
    // (tests: the kinds of representation in the state tree)
    representations() {
      const out = [];
      for (const s of structures()) for (const c of s.components) for (const r of c.representations) out.push(r.cell.transform.params?.type?.name);
      return out;
    },
    dispose() { try { plugin.dispose(); } catch { /* gone */ } }
  };
}
window.ObtMolstar = { create };
