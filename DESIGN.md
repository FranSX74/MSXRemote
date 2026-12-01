# Design

Visual decisions for the MSXRemote web page (`pc/web/index.html`). Product truth is in PRODUCT.md.

## Mode

Operate: a tool used next to the MSX. Familiar controls, system fonts, restrained colour, every state drawn.

## Colour

Restrained: tinted neutrals plus one accent.

| Role | Light | Dark |
| --- | --- | --- |
| Background | #F3F4F9 | #0F1020 |
| Surface | #FFFFFF | #171931 |
| Text | #15172B | #E9EAF5 |
| Muted text | #565B78 | #A2A6C4 |
| Accent (MSX blue, deepened for contrast) | #3C3FD0 | #8587FA |

MSX colours, used only where the MSX itself shows them:
- #5455ED (TMS9918 colour 4): the MSX screen.
- #FFFFFF (colour 15): text on that screen.
- #C95BBA (colour 13): the MSXR cursor, the "live" dot, text selection and the focus ring of the screen. It means "the PC drives the MSX".

## Type

System UI stack at 15 px for everything. Monospace only for data: paths, file names typed for the MSX, the MSX screen and the paste box. Tabular numerals.

## The one authored moment

The MSX screen: SCREEN 0 blue, white text, magenta cursor. It scales its font to fit 32, 40 or 80 columns. With MSXR off, it shows the line the user must type (`BLOAD"MSXR.BIN",R`).

## Components

Panels with a 1 px border and 8 px radius, no shadows. Lists with hairline separators and a 4 px progress bar. Icons are inline SVG at 2 px stroke. Status links in the header use a dot plus words, never colour alone.
