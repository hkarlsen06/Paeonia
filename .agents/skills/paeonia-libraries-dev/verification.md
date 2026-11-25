# Verifying a Libraries.dev effect

## On the simulator

The drawing screen's scenario is `widget-drawing`. Its uploader fakes every send as delivered. Take and open a simulator as `docs/agent-guides/ios-verification.md#checking-how-a-change-moves` describes, then record a send. Taps are in points on the shared iPhone 17 Pro simulators:

```bash
scripts/scenario-record widget-drawing --no-build --out ~/agent-shots/paeonia/<date>-<topic>/<name> --seconds 9 \
  --then "$AD open no.paeonia.app && sleep 1.5 && $AD press 86 686 && sleep 0.5 && $AD press 166 630 && sleep 0.5 && $AD press 200 380 && sleep 1 && $AD press 293 798"
```

That picks pink (86, 686), the paint bucket (166, 630), fills the canvas (200, 380) and taps Send (293, 798). A pen stroke from `agent-device swipe` or `gesture pan` draws nothing visible, so the fill is the only ink that shows. The fill does not always land. A fill is a change of about 40% of the screen in the report, and when it is missing the canvas in the picture is empty.

## Reading the report

- The wave is one `MOTION` of about 1.7 s over 99% of the screen, its box starting at `y=0`. A box starting at about `y=96` means it stopped under the navigation bar.
- The end fade is a `MOTION` of about 0.15 s and 3%. A `CUT` there of over 20% means the picture and the live screen do not line up.
- A stall is a `CUT` in the middle of the wave after a long gap between frames. Check `uptime` first. At a load average over 20 the simulator drops frames on its own, so judge smoothness on the iPhone instead.
- To check the coloured edge against the screen's corners, crop a corner from `recording.mp4` near the end of the wave: `ffmpeg -ss <t> -i recording.mp4 -frames:v 1 -vf "crop=600:600:0:2022" corner.png`.

## On the iPhone

`docs/agent-guides/devices.md` says how to install and drive the developer's iPhone and how to measure hitches. For the drawing screen, open the Us tab ("Oss"), tap the widget preview ("Tegne-widgeten deres"), choose the fill ("Fyll") and a colour, and tap the canvas. A send there is real, and the drawing goes to the partner's widget. Say in your summary how many test drawings you sent.
