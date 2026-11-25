"""Every prompt the agent service sends to a model."""

LOCATE = ('Find on this screenshot: "{query}". Answer only JSON, a list of {{"found": true, "box_2d": [ymin, xmin, '
          'ymax, xmax], "label": "...", "confidence": 0.0 to 1.0}} with coordinates 0 to 1000, the best match first. '
          'An empty list when it is not on the screenshot: never box something else instead.')
CONFIRM = 'Is this picture "{query}" (or does it show it)? Answer only JSON: {{"yes": true}} or {{"yes": false}}.'

WRITE_DIAGRAM = (
    'You draw a small explanatory diagram for someone who is looking at the screenshot. Topic: "{about}". '
    'Title: "{title}". Layout hint: {layout}. A voice will say these phrases in order, and each beat of the diagram '
    'appears while its phrase is said:\n{beats}\n'
    'Answer only JSON that fits the schema. Use 2 to 12 nodes (labels of at most 4 words, details of at most 8 words '
    'or empty), only the arrows that matter, and short lowercase ids. Give exactly {count} beats, one per phrase, in '
    'order; each beat lists the node ids and the edge ids ("from>to") that appear with that phrase, and every node and '
    'edge appears in exactly one beat. Use the "accent" tone for the one thing that matters most, "warn" for a problem '
    'and "good" for a success. Use the names and terms on the screenshot and in the context when they apply.'
    '{context}')

REVISE_DIAGRAM = (
    'You change a diagram that is already drawn. Topic: "{about}". Title: "{title}". Layout hint: {layout}. '
    'The phrases that a voice says over it, in order:\n{beats}\n'
    'The current diagram:\n{previous}\n'
    'The change to make: "{change}".\n'
    'Answer only JSON that fits the schema: the whole new diagram. Keep the id, label, shape and tone of every part '
    'the change does not touch exactly as they are, and keep its beat. Give exactly {count} beats, one per phrase; '
    'put new parts in the beat where they fit best. Use 2 to 12 nodes and labels of at most 4 words.'
    '{context}')

CONTEXT = '\nText that the person is looking at (for names and terms only):\n"""\n{text}\n"""'
