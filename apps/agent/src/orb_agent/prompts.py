"""Every prompt the agent service sends to a model."""

LOCATE = ('Find on this screenshot: "{query}". Answer only JSON, a list of {{"found": true, "box_2d": [ymin, xmin, '
          'ymax, xmax], "label": "...", "confidence": 0.0 to 1.0}} with coordinates 0 to 1000, the best match first. '
          'An empty list when it is not on the screenshot: never box something else instead.')
CONFIRM = 'Is this picture "{query}" (or does it show it)? Answer only JSON: {{"yes": true}} or {{"yes": false}}.'
