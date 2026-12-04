/*
 * Print-style probe, evaluated in the rendered document by probe_cdp.py. Every
 * value here is resolved from the cascade of the vendored carve-css and this
 * repository's themes, which is where the defects hid: a rule in one file
 * silently undoing a rule in the other.
 */
(() => {
  const cs = (el, pseudo) => getComputedStyle(el, pseudo || null);
  const one = (sel) => document.querySelector(sel);
  const body = cs(document.body);

  const hrs = [...document.querySelectorAll('hr')].map((hr) => ({
    inEndnotes: !!hr.closest('[role="doc-endnotes"]'),
    display: cs(hr).display,
  }));

  const headingBreak = cs(one('h2')).breakBefore;
  const ins = one('ins');
  const s = one('s');
  const abbr = one('abbr[title]');
  const nested = one('li > ul');
  const lastCell = one('tbody tr:last-child td');

  const single = one('figure:not(.carve-figure-group):not(.carve-figure-panel) > img');
  const fig = single.closest('figure').getBoundingClientRect();
  const img = single.getBoundingClientRect();

  const group = one('.carve-figure-group');
  const groupCaption = one('.carve-figure-group > figcaption');

  const quotedPre = one('blockquote pre');
  const titled = one('pre[title]');

  const panels = (sel, label) => [...document.querySelectorAll(sel)].map((p) => ({
    marginTop: cs(p).marginTop,
    labelPaddingLeft: cs(p.querySelector(label)).paddingLeft,
  }));

  return {
    fonts: {
      expected: cs(document.documentElement).getPropertyValue('--font-body').trim(),
      body: body.fontFamily,
      paragraph: cs(one('p')).fontFamily,
      heading: cs(one('h2')).fontFamily,
      inline: cs(one('p code')).fontFamily,
      block: cs(one('pre code')).fontFamily,
    },
    carveTokens: Object.fromEntries(['o-Table-Header', 'o-Table-Alignment', 'o-Table-Rowspan', 'o-Table-Colspan',
      'p-Table', 'p-Table-Continuation', 'p-Caption', 'gu-Caption'].map((name) => {
      const el = one(`.tok-${name}`);
      return [name, el && { color: cs(el).color, weight: cs(el).fontWeight, style: cs(el).fontStyle }];
    })),
    diffMarkerIndent: cs(one('pre.has-diff .diff-marker')).textIndent,
    calloutIndent: cs(one('pre .callout')).textIndent,
    definitionBreak: cs(one('dt')).breakAfter,
    tableBreak: cs(one('table')).breakInside,
    rowBreak: cs(one('tbody tr')).breakInside,
    headerWrap: { overflowWrap: cs(one('th')).overflowWrap, wordBreak: cs(one('th')).wordBreak, hyphens: cs(one('th')).hyphens },
    leadIns: ['table', '.mermaid', '.chart'].map((selector) => {
      const p = one(`p:has(+ ${selector})`);
      return { selector, found: !!p, breakAfter: p ? cs(p).breakAfter : null };
    }),
    chartLibrary: typeof window.Chart !== 'undefined',
    chartCanvas: document.querySelectorAll('.chart canvas').length,
    literalMath: [...document.querySelectorAll('p')].find((p) => p.textContent.includes('Literal prose delimiter'))?.innerHTML ?? '',
    longBreak: cs(one('pre.carve-long')).breakInside,
    shortBreak: cs(one('pre:not(.carve-long)')).breakInside,
    hrs,
    headingBreak,
    pageBreakHr: (() => {
      const hr = one('hr.page-break');
      return hr && { breakBefore: cs(hr).breakBefore, border: cs(hr).borderTopStyle, height: cs(hr).height };
    })(),
    ins: { boxShadow: cs(ins).boxShadow, line: cs(ins).textDecorationLine },
    strikeColor: cs(s).color,
    bodyColor: body.color,
    abbrAfter: { display: cs(abbr, '::after').display, content: cs(abbr, '::after').content },
    nestedMarginBottom: cs(nested).marginBottom,
    lastCellBorderBottom: cs(lastCell).borderBottomWidth,
    figure: { leftGap: img.left - fig.left, rightGap: fig.right - img.right },
    groupCaption: {
      width: groupCaption.getBoundingClientRect().width,
      groupWidth: group.getBoundingClientRect().width,
      align: cs(groupCaption).textAlign,
    },
    quotedPreStyle: cs(quotedPre).fontStyle,
    titleLabel: cs(titled, '::after').content,
    tabs: panels('.tabs-panel', '.tabs-label'),
    codeGroups: panels('.code-group-panel', '.code-group-label'),
    math: [...document.querySelectorAll('.math')].map((m) => ({
      katex: !!m.querySelector('.katex'),
      background: cs(m).backgroundColor,
      border: cs(m).borderTopWidth,
    })),
    diagramText: [...document.querySelectorAll('.mermaid svg text, .mermaid svg foreignObject div')]
      .map((t) => parseFloat(cs(t).fontSize)),
    bodySize: parseFloat(body.fontSize),
    bylineBreak: one('.doc-byline') ? cs(one('.doc-byline')).breakBefore : null,
    tocLinks: document.querySelectorAll('.toc a').length,
    taskGlyphs: Object.fromEntries([...document.querySelectorAll('li > input[type="checkbox"]')]
      .map((box) => [box.getAttribute('aria-label') ?? (box.checked ? 'done' : 'open'), cs(box.parentElement, '::before').content])),
    calloutBadges: [...document.querySelectorAll('ol.callouts > li')].map((li) => cs(li, '::before').content),
    codeCallouts: [...document.querySelectorAll('pre b.callout')].map((b) => b.textContent),
    lineOptions: (() => {
      const pre = one('pre.line-numbers');
      const lines = [...pre.querySelectorAll('.line')];
      const badge = cs(one('ol.callouts > li'), '::before');
      const twoDigitBadge = cs([...document.querySelectorAll('ol.callouts > li')][1], '::before');
      pre.style.width = '190px';
      const wrapRows = lines[0].getBoundingClientRect().height / parseFloat(cs(pre.querySelector('code')).lineHeight);
      pre.style.width = '';
      return {
        numbers: lines.map((line) => line.dataset.lineNumber),
        copiedText: pre.querySelector('code').textContent,
        wrapRows,
        gutterContent: cs(lines[0], '::before').content,
        gutterSelection: cs(lines[0], '::before').userSelect,
        highlight: cs(lines[1]).backgroundImage,
        badgeSize: [badge.width, badge.height],
        twoDigitBadgeSize: [twoDigitBadge.width, twoDigitBadge.height],
        codeBadgeSize: [cs(one('pre b.callout')).width, cs(one('pre b.callout')).height],
      };
    })(),
    mathFenceInPre: !!one('pre.math'),
    mathFence: [...document.querySelectorAll('div.math.display')].some((m) => m.textContent.includes('\\sum')),
    attributedMathFence: one('#eq-attributed')?.tagName ?? null,
  };
})()
