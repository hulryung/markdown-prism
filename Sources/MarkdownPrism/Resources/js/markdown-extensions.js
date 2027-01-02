/* markdown-it rules for what GitHub renders beyond the parser's own syntax:
 * math, alerts, front matter and heading anchors. Loaded by both preview
 * shells; `preview.js` installs them.
 */
(function (global) {
  'use strict';

  // --- Math ---
  //
  // Math has to be recognised by the parser. Found afterwards, in the rendered
  // page, it has already been through Markdown: `\\` has become `\`, which
  // collapses every matrix and aligned equation onto one line, `*` has become
  // emphasis, and `'` a curly quote.
  //
  // The rules emit the TeX as text, delimiters included, in a `.math` element.
  // `preview.js` typesets those once the sanitised page is in place, and the
  // diff compares them as they were written.

  var DOLLAR = 0x24;
  var BACKSLASH = 0x5C;

  function isSpace(code) {
    return code === 0x20 || code === 0x09 || code === 0x0A;
  }

  function isEscaped(src, pos) {
    var count = 0;
    while (pos - count - 1 >= 0 && src.charCodeAt(pos - count - 1) === BACKSLASH) count++;
    return count % 2 === 1;
  }

  function findUnescaped(src, delimiter, from) {
    var pos = src.indexOf(delimiter, from);
    while (pos !== -1 && isEscaped(src, pos)) pos = src.indexOf(delimiter, pos + 1);
    return pos;
  }

  /* The math starting at `pos`, or null when the dollar sign there is just a
     dollar sign. Prices and shell variables are far more common than math in
     most documents, so a single `$` has to hug its content, and a closing one
     may not run into a digit: `$5 and $10` is money. */
  function mathAt(src, pos) {
    if (src.charCodeAt(pos) !== DOLLAR) return null;

    var display = src.charCodeAt(pos + 1) === DOLLAR;
    var delimiter = display ? '$$' : '$';
    var start = pos + delimiter.length;
    var end = findUnescaped(src, delimiter, start);
    if (end === -1) return null;

    var tex = src.slice(start, end);
    if (!tex.trim()) return null;

    if (!display) {
      var next = src.charCodeAt(end + 1);
      if (isSpace(src.charCodeAt(start)) || isSpace(src.charCodeAt(end - 1))) return null;
      if (next >= 0x30 && next <= 0x39) return null;
      // GitHub also accepts $`...`$. Any other backtick belongs to a code span
      // the dollar sign has no business reaching into.
      if (/^`[^`]+`$/.test(tex)) {
        tex = tex.slice(1, -1);
      } else if (tex.indexOf('`') !== -1) {
        return null;
      }
    }
    return { display: display, tex: tex, end: end + delimiter.length };
  }

  function mathMarkup(math, escapedTex) {
    var delimiter = math.display ? '$$' : '$';
    return '<span class="math ' + (math.display ? 'math-display' : 'math-inline') + '">' +
      delimiter + escapedTex + delimiter + '</span>';
  }

  /* Raw HTML passes through the parser untouched, so math between its tags is
     picked out here. Its text is already escaped. */
  function mathInHTML(html) {
    var verbatim = 0;
    return html.split(/(<!--[\s\S]*?-->|<[^>]*>)/).map(function (part, index) {
      if (index % 2 === 1) {
        if (/^<(pre|code|script|style|textarea)\b/i.test(part)) verbatim++;
        else if (/^<\/(pre|code|script|style|textarea)\b/i.test(part)) verbatim = Math.max(0, verbatim - 1);
        return part;
      }
      if (verbatim) return part;

      var out = '';
      var last = 0;
      var pos = findUnescaped(part, '$', 0);
      while (pos !== -1) {
        var math = mathAt(part, pos);
        if (math) {
          out += part.slice(last, pos) + mathMarkup(math, math.tex);
          last = math.end;
        }
        pos = findUnescaped(part, '$', math ? math.end : pos + 1);
      }
      return out + part.slice(last);
    }).join('');
  }

  function math(md) {
    md.inline.ruler.before('escape', 'math', function (state, silent) {
      var found = mathAt(state.src, state.pos);
      if (!found || found.end > state.posMax) return false;
      if (!silent) {
        var token = state.push('math_inline', 'span', 0);
        token.content = found.tex;
        token.meta = { display: found.display };
      }
      state.pos = found.end;
      return true;
    });

    // A `$$` block is claimed whole, before a line inside it that starts with
    // `-` or `=` can turn into a list or a heading.
    md.block.ruler.before('fence', 'math_block', function (state, startLine, endLine, silent) {
      if (state.sCount[startLine] - state.blkIndent >= 4) return false;

      function lineText(line) {
        return state.src.slice(state.bMarks[line] + state.tShift[line], state.eMarks[line]);
      }

      var first = lineText(startLine);
      if (first.slice(0, 2) !== '$$') return false;

      var lines = [];
      var text = first.slice(2);
      var line = startLine;
      for (;;) {
        var close = findUnescaped(text, '$$', 0);
        if (close !== -1) {
          // Anything after the closing delimiter makes this a sentence that
          // happens to begin with math, which is the inline rule's business.
          if (text.slice(close + 2).trim()) return false;
          lines.push(text.slice(0, close));
          break;
        }
        lines.push(text);

        line++;
        // Left unclosed, as it is while being typed, `$$` is plain text rather
        // than the start of math that swallows the rest of the document.
        if (line >= endLine) return false;
        text = lineText(line);
        if (text && state.sCount[line] < state.blkIndent) return false;
      }

      var tex = lines.join('\n');
      if (!tex.trim()) return false;
      if (silent) return true;

      var token = state.push('math_block', 'p', 0);
      token.block = true;
      token.content = tex;
      token.map = [startLine, line + 1];
      state.line = line + 1;
      return true;
    }, { alt: ['paragraph', 'reference', 'blockquote', 'list'] });

    md.renderer.rules.math_inline = function (tokens, index) {
      var token = tokens[index];
      return mathMarkup(token.meta, md.utils.escapeHtml(token.content));
    };
    md.renderer.rules.math_block = function (tokens, index, options, env, self) {
      var token = tokens[index];
      return '<p' + self.renderAttrs(token) + '>' +
        mathMarkup({ display: true }, md.utils.escapeHtml(token.content)) + '</p>\n';
    };
    md.renderer.rules.html_block = function (tokens, index) {
      return mathInHTML(tokens[index].content);
    };
  }

  // --- Alerts ---

  var ALERTS = {
    NOTE: 'Note', TIP: 'Tip', IMPORTANT: 'Important', WARNING: 'Warning', CAUTION: 'Caution'
  };

  /* `> [!NOTE]` on a line of its own turns the quote into a labelled callout. */
  function alerts(md) {
    md.core.ruler.after('block', 'alerts', function (state) {
      var tokens = state.tokens;
      for (var i = 0; i + 3 < tokens.length; i++) {
        // GitHub leaves nested ones as quotes.
        if (tokens[i].type !== 'blockquote_open' || tokens[i].level !== 0) continue;
        if (tokens[i + 1].type !== 'paragraph_open') continue;

        var inline = tokens[i + 2];
        var match = /^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\][ \t]*(?:\n|$)/i.exec(inline.content);
        if (!match) continue;
        var rest = inline.content.slice(match[0].length);
        if (!rest && tokens[i + 4] && tokens[i + 4].type === 'blockquote_close') continue;

        var kind = match[1].toUpperCase();
        tokens[i].attrJoin('class', 'markdown-alert markdown-alert-' + kind.toLowerCase());

        var open = new state.Token('paragraph_open', 'p', 1);
        open.block = true;
        open.attrSet('class', 'markdown-alert-title');
        open.map = [inline.map[0], inline.map[0] + 1];
        var title = new state.Token('inline', '', 0);
        title.content = ALERTS[kind];
        title.map = open.map;
        title.children = [];
        var close = new state.Token('paragraph_close', 'p', -1);
        close.block = true;

        if (rest) {
          inline.content = rest;
          inline.map = [inline.map[0] + 1, inline.map[1]];
          tokens[i + 1].map = inline.map;
          tokens.splice(i + 1, 0, open, title, close);
        } else {
          tokens.splice(i + 1, 3, open, title, close);
        }
      }
    });
  }

  // --- Front matter ---

  /* A leading `---` block of `key: value` lines is metadata. Read as Markdown
     it comes out as a rule followed by one enormous heading. */
  function frontMatter(md) {
    md.block.ruler.before('hr', 'front_matter', function (state, startLine, endLine, silent) {
      if (startLine !== 0 || state.level !== 0 || state.parentType !== 'root') return false;

      function lineText(line) {
        return state.src.slice(state.bMarks[line], state.eMarks[line]).replace(/[ \t]+$/, '');
      }

      if (lineText(0) !== '---' || endLine < 3) return false;
      if (!/^(#|[^\s:#][^:]*:(\s|$))/.test(lineText(1))) return false;

      var line = 1;
      while (line < endLine && lineText(line) !== '---' && lineText(line) !== '...') line++;
      if (line >= endLine) return false;
      if (silent) return true;

      var token = state.push('fence', 'code', 0);
      token.info = 'yaml';
      token.markup = '---';
      token.content = state.getLines(1, line, 0, true);
      token.map = [0, line + 1];
      state.line = line + 1;
      return true;
    });
  }

  // --- Heading anchors ---

  /* The anchor GitHub gives a heading. Every space becomes a hyphen of its own,
     so "Links & Images" is `links--images`, and underscores stay. */
  function slugify(text) {
    return text
      .trim()
      .toLowerCase()
      .replace(/[^\p{L}\p{M}\p{N}\p{Pc}\- ]/gu, '')
      .replace(/ /g, '-');
  }

  function plainText(tokens) {
    return tokens.map(function (token) {
      if (token.type === 'image' || token.type === 'html_inline') return '';
      if (token.type === 'softbreak' || token.type === 'hardbreak') return ' ';
      return token.children ? plainText(token.children) : token.content;
    }).join('');
  }

  function headingAnchors(md) {
    // Straight after inline parsing: later rules rewrite the text, and the
    // anchor comes from what was typed.
    md.core.ruler.after('inline', 'heading_anchor', function (state) {
      var used = Object.create(null);
      var tokens = state.tokens;
      for (var i = 0; i + 1 < tokens.length; i++) {
        if (tokens[i].type !== 'heading_open' || tokens[i + 1].type !== 'inline') continue;

        var base = slugify(plainText(tokens[i + 1].children || []));
        if (!base) continue;

        var slug = base;
        while (used[slug] !== undefined) slug = base + '-' + (++used[base]);
        used[slug] = 0;

        tokens[i].attrSet('id', slug);
        // The sanitiser drops an id that is also a property of `document`,
        // such as "title", "links" or "images". This copy survives it.
        tokens[i].attrSet('data-anchor', slug);
      }
    });
  }

  /* The element an in-page link points at, or null. */
  function findAnchor(root, fragment) {
    var id = fragment;
    try { id = decodeURIComponent(fragment); } catch (_) { /* used as written */ }
    if (!id) return null;

    var exact = document.getElementById(id);
    if (exact && root.contains(exact)) return exact;

    var named = root.querySelectorAll('[data-anchor], a[name]');
    var i;
    for (i = 0; i < named.length; i++) {
      if ((named[i].getAttribute('data-anchor') || named[i].getAttribute('name')) === id) return named[i];
    }

    // Other renderers fold runs of hyphens into one and ignore case. Their
    // links still have one obvious target.
    function loose(value) {
      return value.toLowerCase().replace(/-+/g, '-').replace(/^-|-$/g, '');
    }
    for (i = 0; i < named.length; i++) {
      var anchor = named[i].getAttribute('data-anchor');
      if (anchor && loose(anchor) === loose(id)) return named[i];
    }
    return null;
  }

  global.MarkdownExtensions = {
    math: math,
    alerts: alerts,
    frontMatter: frontMatter,
    headingAnchors: headingAnchors,
    findAnchor: findAnchor
  };
})(window);
