(() => {
  const one = (selector) => document.querySelector(selector);
  const style = (selector) => getComputedStyle(one(selector));
  const wave = one('div.wavedrom');
  const vega = one('div.vega-lite svg');
  const label = vega && vega.querySelector('.role-axis-label text');
  const glossary = one('div.glossary');
  const refs = one('.bibliography > .references');
  return {
    referencePadding: style('.bibliography > .references').paddingLeft,
    referenceMarker: getComputedStyle(one('.references li'), '::marker').content,
    glossaryBorders: [getComputedStyle(glossary).borderLeftWidth, style('div.glossary dl.glossary').borderLeftWidth],
    glossaryPadding: [getComputedStyle(glossary).paddingLeft, style('div.glossary dl.glossary').paddingLeft],
    indexPadding: style('div.index > ul.index').paddingLeft,
    indexColumnGap: style('div.index > ul.index').columnGap,
    diagrams: Object.fromEntries(['abc', 'vega-lite', 'graphviz', 'wavedrom'].map((name) => {
      const el = one(`div.${name}`);
      const css = el && getComputedStyle(el);
      return [name, css && { display: css.display, breakInside: css.breakInside, marginBottom: css.marginBottom }];
    })),
    waveImage: wave && [...wave.children].map((el) => el.localName + ':' + (el.naturalWidth > 0)),
    vegaFontSize: label && getComputedStyle(label).fontSize,
  };
})()
