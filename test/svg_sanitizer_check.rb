# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# SvgSanitizer unit checks (no database). Outputs are judged by PARSING them (element local names + namespaces, attribute names/values),
# not by substring search. Covers: script/handler/link/CSS/animation/foreign content, namespace and entity tricks, parser limits (DOCTYPE,
# entities, encodings), size/complexity budgets at and just over each limit, style translation, references, an untouched matplotlib export,
# idempotence. Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/svg_sanitizer_check.rb   (exit 1 on failure)
S = OpenbenchTaskLayout::SvgSanitizer
SVG_NS = 'http://www.w3.org/2000/svg'
RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << ok
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail ? "  (#{detail})" : ''}"
end

def svg(body, attrs = '') = %(<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 100 100"#{attrs}>#{body}</svg>)
DOT = '<rect width="10" height="10"/>'   # something drawable, so the result is not "nothing displayable"

def clean(src) = S.call(src)
def invalid?(src)
  S.call(src)
  false
rescue S::Invalid
  true
end

def doc(out) = Nokogiri::XML(out) { |c| c.strict.nonet }
# every element must be SVG-namespaced and allowed; every attribute un-namespaced and allowed for that element (href only on use)
ALLOWED_ATTRS = S::ATTRIBUTES.transform_values { |list| list + %w(id) }.merge('use' => S::ATTRIBUTES['use'] + %w(id href))
def structurally_clean?(out)
  d = doc(out)
  d.xpath('//*').all? do |n|
    next false unless n.namespace&.href == SVG_NS && ALLOWED_ATTRS.key?(n.name)

    n.attribute_nodes.all? { |a| a.namespace.nil? && ALLOWED_ATTRS[n.name].include?(a.name) } &&
      n.attribute_nodes.none? { |a| a.value =~ /javascript|data:|https?:|url\((?!#)/i }
  end && d.xpath('//comment()|//processing-instruction()').empty? && d.internal_subset.nil?
end
def names(out) = doc(out).xpath('//*').map(&:name)
def first(out, name) = doc(out).xpath('//*').find { |n| n.name == name }

# ---- attacks -------------------------------------------------------------------------------------------------------------------------
attacks = {
  'onload/onclick handlers' => svg(%(<rect width="10" height="10" onclick="alert(1)"/>), ' onload="alert(1)"'),
  'svg script' => svg(%(<script>alert(1)</script>#{DOT})),
  'xhtml script' => svg(%(<script xmlns="http://www.w3.org/1999/xhtml">alert(1)</script>#{DOT})),
  'style element with @import/url()' => svg(%(<style>@import url(https://x/); rect{fill:url(https://x)}</style>#{DOT})),
  'style attribute url()/expression' => svg(%(<rect width="5" height="5" style="fill:url(https://x/a);stroke:expression(alert(1));behavior:url(x.htc)"/>)),
  'foreignObject + HTML' => svg(%(<foreignObject><div xmlns="http://www.w3.org/1999/xhtml"><iframe src="javascript:alert(1)"/></div></foreignObject>#{DOT})),
  'a href javascript' => svg(%(<a href="javascript:alert(1)"><rect width="5" height="5"/></a>#{DOT})),
  'xlink alternate prefix on use' => %(<svg xmlns="#{SVG_NS}" xmlns:foo="http://www.w3.org/1999/xlink" viewBox="0 0 9 9"><defs><path id="p" d="M0 0L1 1"/></defs><use foo:href="javascript:alert(1)"/>#{DOT}</svg>),
  'entity/whitespace tricks in href' => svg(%(<defs><path id="p" d="M0 0L1 1"/></defs><use href="java&#x09;script:alert(1)"/><use href=" &#x23;p"/>#{DOT})),
  'xml:base' => svg(%(<g xml:base="https://evil/">#{DOT}</g>)),
  'external image' => svg(%(<image href="https://evil/x.png" width="5" height="5"/>#{DOT})),
  'external use' => svg(%(<use href="https://evil/x.svg#a"/><use href="data:image/svg+xml,&lt;svg/&gt;#a"/>#{DOT})),
  'set/animate rewriting href' => svg(%(<set attributeName="href" to="javascript:alert(1)"/><animate attributeName="fill" to="red"/>#{DOT})),
  'paint url to outside' => svg(%(<rect width="5" height="5" fill="url(https://x)"/><rect width="5" height="5" fill="url(#a) url(x)"/>#{DOT})),
  'clip-path to nothing' => svg(%(<rect width="5" height="5" clip-path="url(#nonexistent)"/>)),
  'PI stylesheet, comments, CDATA' => %(<?xml-stylesheet href="https://x/a.css"?><!-- c -->#{svg(%(<![CDATA[<script>alert(1)</script>]]>#{DOT}))}),
  'filters, masks, patterns, markers, feImage' => svg(%(<filter id="f"><feImage href="https://x"/></filter><mask id="m"/><pattern id="pt"/><marker id="mk"/>#{DOT})),
  'nested svg and symbol' => svg(%(<svg><script>alert(1)</script></svg><symbol id="s">#{DOT}</symbol>#{DOT})),
  'event attribute via namespaced name' => %(<svg xmlns="#{SVG_NS}" xmlns:ev="http://www.w3.org/2001/xml-events" viewBox="0 0 9 9"><rect width="5" height="5" ev:event="click"/></svg>)
}
attacks.each do |label, src|
  out = clean(src)
  check("attack: #{label}", structurally_clean?(out), out.length > 400 ? "#{out.length} bytes" : out)
rescue S::Invalid => e
  check("attack: #{label} (rejected)", true, e.message)
end
check('external use / data: use dropped', names(clean(attacks['external use'])).count('use').zero?)
check('use href with leading space and entity # kept only when exact', names(clean(attacks['entity/whitespace tricks in href'])).count('use') == 1)
check('rect with clip-path to nothing keeps the shape, drops the attr', first(clean(attacks['clip-path to nothing']), 'rect')['clip-path'].nil?)

# ---- parser -------------------------------------------------------------------------------------------------------------------------
laughs = %(<?xml version="1.0"?><!DOCTYPE svg [<!ENTITY a "aaaaaaaaaa"><!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;"><!ENTITY c "&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;">]>#{svg('<text>&c;</text>')})
t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
check('billion laughs rejected fast', invalid?(laughs) && Process.clock_gettime(Process::CLOCK_MONOTONIC) - t < 0.5)
check('XXE SYSTEM rejected', invalid?(%(<!DOCTYPE svg [<!ENTITY x SYSTEM "file:///etc/passwd">]>#{svg('<text>&x;</text>')})))
check('DOCTYPE with internal subset rejected', invalid?(%(<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd" [<!ENTITY a "b">]>#{svg(DOT)})))
check('SYSTEM-only DOCTYPE rejected', invalid?(%(<!DOCTYPE svg SYSTEM "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">#{svg(DOT)})))
std11 = %(<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">)
check('second DOCTYPE rejected', invalid?(%(#{std11}#{std11}#{svg(DOT)})))
check('stock SVG 1.1 DOCTYPE on one line accepted', !invalid?(%(<?xml version="1.0" encoding="UTF-8"?>\n#{std11}\n#{svg(DOT)})))
check('stock SVG 1.1 DOCTYPE split across lines + lowercase utf-8 accepted',
      !invalid?(%(<?xml version="1.0" encoding="utf-8" standalone="no"?>\n<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN"\n  "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">\n#{svg(DOT)})))
check('stock SVG 1.0 DOCTYPE accepted', !invalid?(%(<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.0//EN" "http://www.w3.org/TR/2001/REC-SVG-20010904/DTD/svg10.dtd">#{svg(DOT)})))
check('UTF-16 with BOM rejected', invalid?("\xFF\xFE".b + svg(DOT).encode('UTF-16LE').b))
check('ISO-8859-1 declaration rejected', invalid?(%(<?xml version="1.0" encoding="ISO-8859-1"?>#{svg(DOT)})))
check('invalid UTF-8 rejected', invalid?(svg("<text>\xC3\x28</text>#{DOT}".b)))
check('SVGZ rejected', invalid?(ActiveSupport::Gzip.compress(svg(DOT))))
check('malformed XML rejected', invalid?(svg('<rect>')))
check('non-SVG root rejected', invalid?('<html xmlns="http://www.w3.org/1999/xhtml"/>'))
check('svg root in no namespace rejected', invalid?('<svg viewBox="0 0 9 9"><rect width="5" height="5"/></svg>'))
check('UTF-8 BOM accepted', !invalid?("\xEF\xBB\xBF".b + svg(DOT).b))
check('nothing displayable rejected', invalid?(svg('<script>alert(1)</script>')))

# ---- limits (at and just over) --------------------------------------------------------------------------------------------------------
def rects(n) = svg('<rect width="1" height="1"/>' * n)
pad = ->(src, size) { src.sub('</svg>', "<desc>#{'x' * (size - src.bytesize - 13)}</desc></svg>") }
check('2 MB accepted', !invalid?(pad.call(svg(DOT), S::MAX_BYTES)))
check('2 MB + 1 rejected', invalid?(pad.call(svg(DOT), S::MAX_BYTES + 1)))
check('20 000 kept elements (root + 19 999) accepted', !invalid?(rects(S::MAX_ELEMENTS - 1)))
check('20 001 kept elements (root + 20 000) rejected', invalid?(rects(S::MAX_ELEMENTS)))
check('50 001 raw elements rejected', invalid?(svg(('<foo xmlns="urn:x"/>' * 50_001) + DOT)))
check('50 001 raw elements with non-ASCII names rejected', invalid?(svg(('<é xmlns="urn:x"/>' * 50_001) + DOT)))
nest = ->(n) { svg(('<g>' * n) + DOT + ('</g>' * n)) }
check('depth 32 accepted', !invalid?(nest.call(30)))   # svg(1) + 30 g + rect = depth 32 (svg counted as depth 1)
check('depth 33 rejected', invalid?(nest.call(31)))
long_path = "M0 0#{' L1 1' * 999}"   # 1 + 2 + 999 * 3 = 3000 tokens
def uses(n, extra = '') = %(<defs><path id="p" d="#{"M0 0#{' L1 1' * 999}"}"/></defs>#{extra}#{'<use href="#p"/>' * n})
# WORK = path tokens per use; 3000 * 666 = 1 998 000 (<= 2 000 000), 3000 * 667 = 2 001 000 (over)
check('WORK at limit via use accepted', !invalid?(svg(uses(666))))
check('WORK over limit via use rejected', invalid?(svg(uses(667))))
# inherited gradient paint (2 stops) + clip (rect: 4 numbers) per use: (3000 + 2 + 4) * 665 = 1 998 990 ok; * 666 = 2 001 996 over
grad = '<defs><linearGradient id="g"><stop offset="0" stop-color="red"/><stop offset="1" stop-color="blue"/></linearGradient><clipPath id="c"><rect x="0" y="0" width="5" height="5"/></clipPath></defs>'
check('WORK with inherited paint + clip at limit accepted', !invalid?(svg(%(#{grad}<g fill="url(#g)" clip-path="url(#c)">#{uses(665)}</g>))))
check('WORK with inherited paint + clip over limit rejected', invalid?(svg(%(#{grad}<g fill="url(#g)" clip-path="url(#c)">#{uses(666)}</g>))))
check('one big clipPath applied to many shapes counted', invalid?(svg(%(<defs><clipPath id="c"><path d="#{long_path}"/></clipPath></defs>#{'<rect width="1" height="1" clip-path="url(#c)"/>' * 667}))))
check('duplicate id rejected', invalid?(svg('<rect id="a" width="1" height="1"/><rect id="a" width="1" height="1"/>')))
check('|v| > 1e6 dropped', first(clean(svg('<rect width="1000001" height="1"/><circle r="1"/>')), 'rect')['width'].nil?)
check('1e309 / NaN dropped', first(clean(svg('<rect width="1e309" height="NaN"/><circle r="1"/>')), 'rect').attributes.empty?)
# caps with a 2 % + 1 px margin, whole pixels: side ceil(v * 1.02 + 1) <= 10 000 -> v <= 9802.9; area of the margined sides <= 40 MP
check('root width 9 802 px accepted (margined 9 999.04 -> 10 000)', !invalid?(svg(DOT, ' width="9802" height="10"')))
check('root width 9 804 px rejected (margined 10 001.08)', invalid?(svg(DOT, ' width="9804" height="10"')))
check('root width 7 353 pt rejected (9 804 px)', invalid?(svg(DOT, ' width="7353pt" height="10"')))
check('root area over 40 MP after margin rejected (6 250 x 6 200)', invalid?(svg(DOT, ' width="6250" height="6200"')))
check('root area under 40 MP after margin accepted (6 150 x 6 150)', !invalid?(svg(DOT, ' width="6150" height="6150"')))
check('sub-pixel side rejected: 0.025px x 9000px', invalid?(svg(DOT, ' width="0.025px" height="9000px"')))
check('a single declared side gets the margin too (9 900 px wide, no height, no viewBox) rejected',
      invalid?(%(<svg xmlns="#{SVG_NS}" width="9900px">#{DOT}</svg>)) && !invalid?(%(<svg xmlns="#{SVG_NS}" width="9800px">#{DOT}</svg>)))
check('numbers with more than 7 integer digits in viewBox are dropped (browser single-precision parsing)',
      first(clean(%(<svg xmlns="#{SVG_NS}" width="100px" viewBox="#{'0' * 40} 0 5 4">#{DOT}</svg>)), 'svg')['viewBox'].nil?)
check('lengths that browsers reject ("100.", "1e3") are dropped, so the size is derived like the browser does',
      invalid?(%(<svg xmlns="#{SVG_NS}" width="100px" height="100.px" viewBox="0 0 1 110">#{DOT}</svg>)) &&
      first(clean(svg(DOT, ' width="1e2" height="50"')), 'svg')['width'].nil?)
check('both sides given still get the margin: 15.609375px x 9999.365625px (Chromium ratio 1:641 -> 10 005.6) rejected',
      invalid?(svg(DOT, ' width="15.609375px" height="9999.365625px"')))
check('width only: height derived from the viewBox aspect (10 000 000) rejected', invalid?(%(<svg xmlns="#{SVG_NS}" width="1000" viewBox="0 0 1 10000">#{DOT}</svg>)))
check('height only: width derived from the viewBox aspect rejected', invalid?(%(<svg xmlns="#{SVG_NS}" height="1000" viewBox="0 0 10000 1">#{DOT}</svg>)))
check('tiny viewBox (< 0.001) dropped, so nothing is derived from it',
      first(clean(%(<svg xmlns="#{SVG_NS}" width="1000" viewBox="0 0 1e-320 1000">#{DOT}</svg>)), 'svg')['viewBox'].nil? &&
      first(clean(%(<svg xmlns="#{SVG_NS}" width="1000" viewBox="0 0 0.0009 1">#{DOT}</svg>)), 'svg')['viewBox'].nil? &&
      first(clean(%(<svg xmlns="#{SVG_NS}" width="10" viewBox="0 0 0.001 0.001">#{DOT}</svg>)), 'svg')['viewBox'] == '0 0 0.001 0.001')
check('viewBox with leading whitespace sized like the browser (5000 x 10001) rejected',
      invalid?(%(<svg xmlns="#{SVG_NS}" width="5000" viewBox=" 0 100 5000 10001">#{DOT}</svg>)))
check('viewBox the browser would reject (leading/trailing/double comma) is dropped',
      [',0 100 5000 10001', '0 0 100 100,', '0,,0,100,100', '0 0 100'].all? { |vb| first(clean(%(<svg xmlns="#{SVG_NS}" width="100" viewBox="#{vb}">#{DOT}</svg>)), 'svg')['viewBox'].nil? } &&
      first(clean(%(<svg xmlns="#{SVG_NS}" width="100" viewBox="0, 0 ,100,100">#{DOT}</svg>)), 'svg')['viewBox'] == '0, 0 ,100,100')
check('sub-pixel declared width with a tall viewBox rejected: 0.79px + viewBox 0 0 1 12600',
      invalid?(%(<svg xmlns="#{SVG_NS}" width="0.79px" viewBox="0 0 1 12600">#{DOT}</svg>)))
check('derived side with the margin: 15.609375px + viewBox 0 0 1 640.6 (Chromium 10 005.6) rejected',
      invalid?(%(<svg xmlns="#{SVG_NS}" width="15.609375px" viewBox="0 0 1 640.6">#{DOT}</svg>)))
check('derived side inside the margin accepted: width 10px + viewBox 0 0 1 970 (9700 -> margined 9895)',
      !invalid?(%(<svg xmlns="#{SVG_NS}" width="10px" viewBox="0 0 1 970">#{DOT}</svg>)))
check('width only with a moderate aspect accepted', !invalid?(%(<svg xmlns="#{SVG_NS}" width="800" viewBox="0 0 4 3">#{DOT}</svg>)))
check('root width % treated as absent', first(clean(svg(DOT, ' width="100%" height="10"')), 'svg')['width'].nil?)
check('33 gradient stops rejected', invalid?(svg(%(<defs><linearGradient id="g">#{'<stop offset="0"/>' * 33}</linearGradient></defs>#{DOT}))))
check('32 gradient stops accepted', !invalid?(svg(%(<defs><linearGradient id="g">#{'<stop offset="0"/>' * 32}</linearGradient></defs>#{DOT}))))
check('dasharray of 16 kept, 17 dropped', first(clean(svg('<line x2="9" stroke="red" stroke-dasharray="1,2,1,2,1,2,1,2,1,2,1,2,1,2,1,2"/>')), 'line')['stroke-dasharray'] &&
      first(clean(svg('<line x2="9" stroke="red" stroke-dasharray="1 2 1 2 1 2 1 2 1 2 1 2 1 2 1 2 1"/>')), 'line')['stroke-dasharray'].nil?)
check('dasharray summing to 0 dropped', first(clean(svg('<line x2="9" stroke="red" stroke-dasharray="0,0"/>')), 'line')['stroke-dasharray'].nil?)
use_targets = {
  'use -> use' => '<defs><path id="p" d="M0 0L1 1"/></defs><use id="u" href="#p"/><use href="#u"/>',
  'use -> g' => '<defs><path d="M0 0"/></defs><g id="gg"><rect width="1" height="1"/></g><use href="#gg"/>',
  'use -> shape outside defs' => '<rect id="r" width="1" height="1"/><use href="#r"/>',
  'use -> target with clip-path' => '<defs><clipPath id="c"><rect width="1" height="1"/></clipPath><path id="p" d="M0 0L1 1" clip-path="url(#c)"/></defs><use href="#p"/>',
  'use -> target with own gradient fill' => %(#{grad}<defs><path id="p" d="M0 0L1 1" fill="url(#g)"/></defs><use href="#p"/>)
}
use_targets.each do |label, body|
  count = names(clean(svg(body + DOT))).count('use')
  check("#{label}: only the eligible use survives", count == (label == 'use -> use' ? 1 : 0), "uses=#{count}")
end
check('conflicting href forms rejected', invalid?(svg('<defs><path id="p" d="M0 0"/><path id="q" d="M0 0"/></defs><use href="#p" xlink:href="#q"/>')))
check('gradient href (inheritance) dropped', first(clean(svg(%(<defs><linearGradient id="a"/><linearGradient id="b" href="#a"/></defs>#{DOT}))), 'linearGradient')['href'].nil?)

# ---- style translation --------------------------------------------------------------------------------------------------------------
r = first(clean(svg('<rect width="5" height="5" style="fill: #1f77b4; stroke: url(https://x)"/>')), 'rect')
check('style: valid fill kept as attribute, url() stroke dropped', r['fill'] == '#1f77b4' && r['stroke'].nil? && r['style'].nil?)
r = first(clean(svg('<rect width="5" height="5" fill="red" style="fill: blue; fill: bogus(1); stroke-width: 2 !important"/>')), 'rect')
check('style: overrides attribute, last VALID wins, !important dropped', r['fill'] == 'blue' && r['stroke-width'] == '2')
r = first(clean(svg('<rect width="5" height="5" style="transform: scale(9); d: path(\'M0 0\'); clip-path: url(#x); width: 99"/>')), 'rect')
check('style: geometry/transform/clip-path ignored', r['transform'].nil? && r['clip-path'].nil? && r['width'] == '5')
r = first(clean(svg('<rect width="5" height="5" style="fill: url(#removedGradient) red"/>')), 'rect')
check('style: fill url(#removed) with fallback -> fallback color', r['fill'] == 'red')
r = doc(clean(svg(%(#{grad}<rect width="5" height="5" fill="url(#g)"/>)))).xpath('//*').reverse.find { |n| n.name == 'rect' }
check('gradient fill url(#g) kept', r['fill'] == 'url(#g)')
t = first(clean(svg('<text x="1" y="2" style="font-family: DejaVu Sans; font-size: 12px; fill: #000">Hi <tspan>there</tspan></text>')), 'text')
check('text styles kept, text content kept', t['font-family'] == 'DejaVu Sans' && t['font-size'] == '12px' && t.text == 'Hi there')

# ---- real export + idempotence ------------------------------------------------------------------------------------------------------
src = File.binread(File.expand_path('fixtures/matplotlib_flat.svg', __dir__))
out = clean(src)
check('matplotlib 3.10.8 export (untouched) accepted', true, "#{src.bytesize} -> #{out.bytesize} bytes")
check('matplotlib: structurally clean', structurally_clean?(out))
check('matplotlib: all <use> kept (markers + glyphs)', src.scan('<use').size == names(out).count('use'), "#{names(out).count('use')} uses")
check('matplotlib: clip paths kept', doc(out).xpath('//*').count { |n| n['clip-path'] } >= 3)
check('matplotlib: dashed line kept', out.include?('stroke-dasharray'))
check('idempotent (matplotlib)', clean(out) == out)
check('idempotent (attack sample)', clean(clean(attacks['xlink alternate prefix on use'])) == clean(attacks['xlink alternate prefix on use']))

passed = RESULTS.count(true)
puts "SUMMARY: #{passed}/#{RESULTS.size} passed"
exit(passed == RESULTS.size ? 0 : 1)
