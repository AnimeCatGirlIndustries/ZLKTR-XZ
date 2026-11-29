import csv, sys, math
rows = list(csv.DictReader(open(sys.argv[1])))
for r in rows:
    r['st'] = r['state'].rstrip('*')
    for k in ('ms','platter_counts','platter_speed','deck_frames_moved','expected_frames','err_frames','step','correction'): r[k] = float(r[k])
print('transitions:', [(r['ms'], r['st']) for r in rows if r['state'].endswith('*')])
moving = [r for r in rows if abs(r['platter_speed']) > 0]
print('blocks', len(rows), 'with platter moving', len(moving), 'past newest reply while moving', sum(int(r['past_newest']) for r in rows))
held = [r for r in rows if r['st'] == 'held']
if held:
    e = [r['err_frames'] - 0 for r in held]
    print('held blocks', len(held), 'err frames (deck - platter place at read time): min %.0f max %.0f' % (min(e), max(e)))
# silent blocks while the platter is turning (step 0 but the tracker says moving, or the tracker says 0 while counts are still coming)
sil = [r for r in rows if r['st']=='held' and r['step']==0]
print('held blocks at step 0:', len(sil))
# step roughness: |step - platter_speed| relative, and block-to-block change of step
jumps = []
for a, b in zip(rows, rows[1:]):
    if a['st']=='held' and b['st']=='held' and abs(a['step'])>0.2 and abs(b['step'])>0.2:
        jumps.append(abs(b['step']-a['step'])/abs(a['step']))
if jumps:
    jumps.sort(); print('block-to-block step change while >0.2x: median %.1f%% p90 %.1f%% max %.1f%%' % (jumps[len(jumps)//2]*100, jumps[int(len(jumps)*.9)]*100, jumps[-1]*100))
dropouts = 0; run = 0; worst = 0
for a, b, c in zip(rows, rows[1:], rows[2:]):
    if abs(a['step'])>0.2 and abs(c['step'])>0.2 and abs(b['step'])<0.02: dropouts += 1
print('single-block drop-outs (step >0.2x, then ~0, then >0.2x):', dropouts)
# zero-step runs inside motion: count blocks with step==0 between first and last moving block
if moving:
    i0 = rows.index(moving[0]); i1 = rows.index(moving[-1])
    z = [r for r in rows[i0:i1+1] if abs(r['step']) < 0.001]
    print('blocks between first and last platter motion: %d, of which silent (step<0.001): %d' % (i1-i0+1, len(z)))
last = rows[-1]
print('end: state %s platter %.1f counts = %.0f frames; deck moved %.0f frames; error %.1f frames (%.2f counts)' % (last['st'], last['platter_counts'], last['expected_frames'], last['deck_frames_moved'], last['err_frames'], last['err_frames']/12.25))
