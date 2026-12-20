# Verifying a Libraries.dev effect

## On the simulator

Record the effect in a local scenario. While it runs, tap a control and start a scroll. Check both the recording and the resulting state. Each gesture should reach its target on the first try.

For drawing, use the widget-drawing scenario. Draw a stroke, tap Update widget, then choose another color immediately. The local uploader completes without sending to a partner. Check that the new color is selected.

## On the iPhone

`docs/ios/devices.md` says how to install and drive the developer's iPhone and how to measure hitches. For the drawing screen, open the Us tab ("Oss"), tap the widget preview ("Tegne-widgeten deres"), choose the fill ("Fyll") and a colour, and tap the canvas. A send there is real, and the drawing goes to the partner's widget. Say in your summary how many test drawings you sent.
