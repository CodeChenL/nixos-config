"""Generate the Unit-00 additions in the writable, pinned EVA source tree."""
import base64
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import wave

from fontTools import subset
from fontTools.ttLib import TTFont
import pyopenjtalk


# Keep the original Mincho coverage plus the new labels and diagram captions.
fonts = Path('assets/fonts')
mincho = fonts / 'eva-mincho.woff2'
chars = set(TTFont(mincho).getBestCmap())
chars.update(map(ord, '零ファーストチルドレン汎用人型決戦兵器人造人間エヴァンゲリオン'))
font = TTFont(sys.argv[1], recalcTimestamp=False)
sub = subset.Subsetter(options=subset.Options(name_IDs=['*'], name_languages=['*']))
sub.populate(unicodes=chars)
sub.subset(font)
font.flavor = 'woff2'
font.save(mincho)

# Reuse upstream's lettering, scale, callouts and armour-plate badge.
os.environ['EVA_FONT_SRC'] = os.environ['TMPDIR']
for name, file in [('NotoSerifCJKjp-Black.otf', mincho), ('BarlowCondensed-SemiBold.ttf', fonts / 'eva-condensed-semibold.woff2')]:
    (Path(os.environ['EVA_FONT_SRC']) / name).symlink_to(file.resolve())
art = runpy.run_path('scripts/gen-backdrop.py')
Path('src/client/backdrop-right-00.svg').write_text(art['right_svg']('00'))
Path('src/client/mark-00.svg').write_text(art['mark_svg']('00'))

# Only the two lines naming this unit are new. Keep all shared recordings.
voice = Path('assets/voice')
lines = subprocess.check_output(['node', '--input-type=module', '-e', '''
    import { getUnit, voiceLines } from './src/shared/units.js';
    console.log(JSON.stringify(voiceLines(getUnit('00')).filter(line => !line.shared)));
'''])
for line in json.loads(lines):
    samples, rate = pyopenjtalk.tts(line['voice'], speed=1.12)
    with wave.open('line.wav', 'wb') as audio:
        audio.setparams((1, 2, rate, 0, 'NONE', ''))
        audio.writeframes((samples * (29000 / abs(samples).max())).astype('<i2').tobytes())
    subprocess.run(['lame', '--silent', '-b', '64', '--resample', '24', 'line.wav', voice / f"00-{line['id']}.mp3"], check=True)

clips = {f.name: base64.b64encode(f.read_bytes()).decode() for f in sorted(voice.glob('*.mp3'))}
Path('lib/client.voice.js').write_text(
    'window.__ModuleLoader__.load({id:"dsh-theme-eva",chunk:"client.voice.js",'
    'factory:()=>({clips:' + json.dumps(clips) + '})});\n'
)
with Path('NOTICE.md').open('a') as notice:
    notice.write('''
## Local Unit-00 additions

The two 00-*.mp3 announcements were synthesized offline using Open JTalk and
HTS Voice “Mei” by the MMDAgent Project Team, © 2009–2013 Nagoya Institute of
Technology, Department of Computer Science (https://creativecommons.org/licenses/by/3.0/).
The original 14 announcer clips retain the terms above.
The blue palette takes inspiration from https://github.com/zzstar101/kiseki-theme-rei-ayanami.
''')
