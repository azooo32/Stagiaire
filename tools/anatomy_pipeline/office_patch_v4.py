"""Office window update for viewer v4 (run ON THE SERVER with python3).

    python3 office_patch_v4.py /var/www/stagiaire.site/agents/anatomy3d-office.js

- preview iframe uses the v4 viewer (anatomy-viewer.html?v=4)
- tools that the new app build supports move out of the "next update" list:
  layers + pen (default on), isolate / ghost / explode / measure / autorotate
  (default off)
- setToolsUi uses each tool's own default instead of "listed = on"

Copy assets/anatomy_viewer/index.html to
/var/www/stagiaire.site/agents/anatomy-viewer.html first, and bump the
office script tag (?v=) in review-team-3d-*.html afterwards.
Writes a .bak-v4 copy next to the file before changing it.
"""
import shutil
import sys

p = sys.argv[1]
s = open(p, encoding='utf-8').read()
shutil.copyfile(p, p + '.bak-v4')


def rep(a, b):
    global s
    if s.count(a) != 1:
        raise SystemExit(f'pattern found {s.count(a)} times: {a[:70]!r}')
    s = s.replace(a, b)


rep("const VIEWER = '/agents/anatomy-viewer.html?v=3';", "const VIEWER = '/agents/anatomy-viewer.html?v=4';")

rep("""  // Tools of the next app update: the owner can switch them on now, the current app ignores them.
  const SOON = [['layers', '🧬 الطبقات: إظهار وإخفاء وشفافية'], ['pen', '🖊️ القلم على الـ3D'], ['isolate', '🎯 إظهار جزء وحده / إخفاؤه'],
    ['explode', '💥 تفكيك العظام'], ['ghost', '👻 العظام المجاورة شفافة'], ['bodymap', '🧍 خريطة الجسم'], ['planes', '📐 القص بالمستويات التشريحية'],
    ['measure', '📏 القياس بالملم'], ['autorotate', '🔄 الدوران التلقائي'], ['snapshot', '📸 لقطة إلى الملاحظات'],
    ['muscle_ends', '➕➖ أطراف العضلة'], ['motion', '🦾 الحركة']];""",
    """  // Tools of the new app build (viewer v4): older builds ignore them.
  const NEW = [['layers', '🧬 الطبقات: إظهار وإخفاء وشفافية', true], ['pen', '🖊️ القلم على الـ3D', true],
    ['isolate', '🎯 إظهار جزء وحده / إخفاؤه', false], ['ghost', '👻 الأجزاء الأخرى شفافة', false],
    ['explode', '💥 تفكيك العظام', false], ['measure', '📏 القياس بالملم', false], ['autorotate', '🔄 الدوران التلقائي', false]];
  // Not built yet: the owner can switch them on now, no app uses them.
  const SOON = [['bodymap', '🧍 خريطة الجسم'], ['planes', '📐 القص بالمستويات التشريحية'],
    ['snapshot', '📸 لقطة إلى الملاحظات'], ['muscle_ends', '➕➖ أطراف العضلة'], ['motion', '🦾 الحركة']];
  const TOOL_DEFAULT = Object.fromEntries([...TOOLS, ...NEW].map(([k, , on]) => [k, on]));""")

rep("""  $('a3tools').innerHTML = TOOLS.map(([k, t, on]) => `<label><input type="checkbox" data-tool="${k}" ${on ? 'checked' : ''}> ${t}</label>`).join('')
    + SOON.map""",
    """  $('a3tools').innerHTML = TOOLS.map(([k, t, on]) => `<label><input type="checkbox" data-tool="${k}" ${on ? 'checked' : ''}> ${t}</label>`).join('')
    + NEW.map(([k, t, on]) => `<label title="في نسخة التطبيق الجديدة؛ النسخ الأقدم تتجاهله"><input type="checkbox" data-tool="${k}" ${on ? 'checked' : ''}> ${t} <span class="muted">· جديد</span></label>`).join('')
    + SOON.map""")

rep("""      const k = i.dataset.tool, def = TOOLS.some(x => x[0] === k), v = tools ? tools[k] : undefined;""",
    """      const k = i.dataset.tool, def = TOOL_DEFAULT[k] === true, v = tools ? tools[k] : undefined;""")

open(p, 'w', encoding='utf-8').write(s)
print('patched', p)
