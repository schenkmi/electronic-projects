#!/usr/bin/env python3
"""Draws docs/i2s-frame.svg and docs/pcm1704-word.svg from a simulation of the
GW1N-UV4 design (2x filter, without dither and noise shaping, so that the bits can be
compared). Needs iverilog and matplotlib. Run it from any directory."""
import os, subprocess, tempfile
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

DOCS = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.dirname(DOCS)
LEFT, RIGHT, AT, N = 0xA5C3F17E, 0x5A3C0E81, 20, 100     # one sample pair, the rest is silence
T = 40.69                                               # ns, one period of clk
INK, MUTED, BLUE, ORANGE = "#191919", "#666666", "#257de0", "#f47230"
plt.rcParams.update({"font.size": 9, "text.color": INK, "svg.hashsalt": "i2s"})

def simulate():
    """Returns {signal: [(time in ns, value), ...]} for the signals of tb_os"""
    with tempfile.TemporaryDirectory() as tmp:
        with open(f"{tmp}/stim.hex", "w") as f:
            for i in range(N): f.write(f"{(LEFT << 32 | RIGHT) if i == AT else 0:016x}\n")
        with open(f"{tmp}/d.v", "w") as f:
            f.write('module d; initial begin $dumpfile("w.vcd"); $dumpvars(1, tb_os); end endmodule\n')
        src = ("gw1n_uv4_top hq_os_pcm1704 i2s_rx pcm1704_tx pcm1704_model tb_os_pcm1704").split()
        subprocess.run(["iverilog", "-g2012", "-DUV4", f"-I{SRC}", "-Ptb_os.OSR=2", f"-Ptb_os.N={N}",
                        "-Ptb_os.DITHER=0", "-Ptb_os.SHAPE=0", "-s", "tb_os", "-s", "d", "-o", f"{tmp}/a",
                        *(f"{SRC}/{s}.v" for s in src), f"{tmp}/d.v"], check=True)
        subprocess.run(["vvp", "a"], cwd=tmp, check=True, capture_output=True)
        names, ev, t, depth = {}, {}, 0, 0
        for line in open(f"{tmp}/w.vcd"):
            w = line.split()
            if not w: continue
            if w[0] == "$var": names[w[4]] = w[3]
            elif w[0][0] == "#": t = int(w[0][1:]) / 1000
            elif w[0][0] in "01x" and len(w) == 1: ev.setdefault(w[0][1:], []).append((t, w[0][0]))
            elif w[0][0] == "b": ev.setdefault(w[1], []).append((t, w[0][1:]))
    return {n: ev.get(i, []) for n, i in names.items()}

def wave(ax, ev, y, t0, a, b, color):
    """Digital signal as a step line, x in clocks after t0"""
    pts = [(a, 0)]
    for t, v in ev:
        x = (t - t0) / T
        if x <= a: pts[0] = (a, int(v == "1"))
        elif x < b: pts += [(x, pts[-1][1]), (x, int(v == "1"))]
    pts.append((b, pts[-1][1]))
    ax.plot([p[0] for p in pts], [y + 0.6*p[1] for p in pts], color=color, lw=1.2, solid_joinstyle="miter")

def axes(height, names, a, b, title):
    fig, ax = plt.subplots(figsize=(9.5, height), layout="constrained")
    for i, n in enumerate(names):
        ax.text(a - (b-a)*0.01, -i*1.25 + 0.3, n, ha="right", va="center")
    ax.set(xlim=(a, b), yticks=[], xlabel="Clocks (1 clock = 40.7 ns)")
    ax.set_title(title, loc="left", fontsize=11, color=INK)
    for s in ("top", "right", "left"): ax.spines[s].set_visible(False)
    return fig, ax

def save(fig, name):
    fig.savefig(f"{DOCS}/{name}.svg", facecolor="white", metadata={"Date": None})

s = simulate()
start = [t for t, v in s["idx"] if "x" not in v and int(v, 2) == AT][0]
frame = [t for t, v in s["lrck"] if v == "0" and t <= start][-1]

# One I2S frame
fig, ax = axes(2.9, ["i2s_bck", "i2s_lrck", "i2s_data"], 0, 66, "One I2S frame, 2x mode")
for i, (n, c) in enumerate((("bck", MUTED), ("lrck", INK), ("sd", BLUE))):
    wave(ax, s[n], -i*1.25, frame, 0, 66, c)
for x, t in ((1, "left, 32 bit"), (33, "right, 32 bit")):
    ax.annotate("", (x, -3.05), (x + 32, -3.05), arrowprops=dict(arrowstyle="<->", color=ORANGE, lw=1))
    ax.text(x + 16, -3.4, t, ha="center", va="center", color=ORANGE)
ax.set(ylim=(-3.7, 0.9), xticks=range(0, 65, 8))
save(fig, "i2s-frame")

# One DAC word
hit = [t for t, v in s["ol"] if "x" not in v and int(v, 2) == (LEFT + 128) >> 8][0]
fall = [t for t, v in s["w"] if v == "0" and t < hit][-1]
t0 = fall - 25.5*T                                      # clock 0 = valid of pcm1704_tx
fig, ax = axes(4.0, ["dac_bclk", "dac_data_l", "dac_data_r", "dac_wclk", "both outputs"], 0, 33,
               "One word to both PCM1704")
for i, (n, c) in enumerate((("b", MUTED), ("dl", BLUE), ("dr", BLUE), ("w", INK))):
    wave(ax, s[n], -i*1.25, t0, 0, 33, c)
for bit in range(24):
    ax.text(25 - bit, -1.25 - 0.32, str(bit), ha="center", va="center", fontsize=7, color=MUTED)
x = (hit - t0) / T
ax.plot([0, x], [-4.7, -4.7], color=MUTED, lw=1.2); ax.plot([x, 33], [-4.7, -4.7], color=ORANGE, lw=2.5)
ax.text(13, -4.52, "previous sample", ha="center", va="bottom", color=MUTED)
ax.text((x + 33)/2, -4.52, "new sample", ha="center", va="bottom", color=ORANGE)
for xx, c in (((fall - t0)/T, INK), (x, ORANGE)):
    ax.axvline(xx, color=c, lw=0.8, ls=(0, (3, 3)), zorder=0)
ax.set(ylim=(-5.0, 0.9), xticks=range(0, 33, 4))
save(fig, "pcm1704-word")
word = lambda n: int([v for t, v in s[n] if t <= hit + 1][-1], 2)
print(f"left {word('ol'):06X}, right {word('or_'):06X}, outputs change {x:.1f} clocks after valid")
