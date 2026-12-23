# Roboto

`Roboto-Regular.ttf`: the GUI's built-in font, carried inside the GUI library (and the editor's splash)
so every game draws text with no font file to ship, and a real typeface for the font tests to parse
and bake.

- **License:** Apache License 2.0 (`LICENSE.txt`; it joins the third-party notices every build carries)
- **Source:** https://fonts.google.com/specimen/Roboto

A real font rather than a synthesised one: the parsing paths under test are the name table,
the glyph tables and the kerning tables, and a hand-built fixture would only exercise the
shapes it was built to have. What it costs is that the tests assert RELATIONS between
metrics rather than exact numbers, since the numbers belong to this typeface.
