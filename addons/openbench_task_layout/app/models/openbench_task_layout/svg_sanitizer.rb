# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Turns an uploaded SVG into a "flat vector figure" (line / scatter / bar plots, diagrams: matplotlib, R, plain-SVG exports) that is safe
  # to serve as image/svg+xml. Shown only through <img> by ImagesController#svg, which adds a sandboxing CSP (second layer).
  #
  # The output is a NEW document built from an allowlist (elements by SVG namespace + local name, attributes by namespace + name, every
  # value parsed in full); nothing of the source (namespace declarations, PIs, comments, CDATA, DOCTYPE, unknown attributes) is copied.
  # Dropped with their subtree: script, style, foreignObject, a, image, filters, masks, patterns, markers, animation, symbol, nested svg,
  # textPath... `style` attributes are not CSS here: allowlisted declarations become presentation attributes. References are only
  # `#id` to kept targets: fill/stroke -> gradient, clip-path -> clipPath, <use> -> a plain shape directly inside <defs> without references
  # (no chains, no cycles). Size and work budgets bound server parsing and browser rendering. Raises Invalid with a short reason.
  # Plan: .trial/bugfix/svg-display-plan/plan-v7.md (local evaluation notes).
  class SvgSanitizer
    class Invalid < StandardError; end

    PROFILE_VERSION = 1
    MAX_BYTES = 2 * 1024 * 1024
    MAX_RAW_ELEMENTS = 50_000
    MAX_ELEMENTS = 20_000
    MAX_DEPTH = 32
    MAX_WORK = 2_000_000
    MAX_STOPS = 32
    MAX_NUMBER = 1e6
    MAX_SIDE = 10_000
    MAX_AREA = 40_000_000

    SVG_NS = 'http://www.w3.org/2000/svg'
    XLINK_NS = 'http://www.w3.org/1999/xlink'

    # The two standard public DOCTYPEs exporters write (matplotlib splits it across lines); stripped as text, any other DOCTYPE is refused.
    DOCTYPE = %r{<!DOCTYPE\s+svg\s+PUBLIC\s+(?:"-//W3C//DTD\x20SVG\x201\.1//EN"\s+"http://www\.w3\.org/Graphics/SVG/1\.1/DTD/svg11\.dtd"|
                 "-//W3C//DTD\x20SVG\x201\.0//EN"\s+"http://www\.w3\.org/TR/2001/REC-SVG-20010904/DTD/svg10\.dtd")\s*>}x
    PROLOG_DOCTYPE = /\A(?<head>(?:<\?xml[^>]*\?>)?(?:\s|<!--(?:(?!-->).)*-->)*)#{DOCTYPE}/m

    SHAPES = %w(path rect circle ellipse line polyline polygon).freeze
    GRADIENTS = %w(linearGradient radialGradient).freeze
    GEOMETRY = {
      'path' => %w(d), 'rect' => %w(x y width height rx ry), 'circle' => %w(cx cy r), 'ellipse' => %w(cx cy rx ry),
      'line' => %w(x1 y1 x2 y2), 'polyline' => %w(points), 'polygon' => %w(points)
    }.freeze
    PAINT = %w(fill fill-opacity fill-rule stroke stroke-width stroke-opacity stroke-linecap stroke-linejoin stroke-miterlimit
               stroke-dasharray stroke-dashoffset opacity color display visibility clip-rule vector-effect).freeze
    TEXT = %w(font-family font-size font-weight font-style text-anchor dominant-baseline letter-spacing).freeze
    ATTRIBUTES = {
      'svg' => %w(width height viewBox preserveAspectRatio version) + PAINT,
      'g' => %w(transform clip-path) + PAINT,
      'defs' => [], 'title' => [], 'desc' => [],
      'text' => %w(x y dx dy transform) + TEXT + PAINT,
      'tspan' => %w(x y dx dy) + TEXT + PAINT,
      'use' => %w(x y transform clip-path) + PAINT,
      'linearGradient' => %w(x1 y1 x2 y2 gradientUnits gradientTransform spreadMethod),
      'radialGradient' => %w(cx cy r fx fy fr gradientUnits gradientTransform spreadMethod),
      'stop' => %w(offset stop-color stop-opacity),
      'clipPath' => %w(clipPathUnits transform)
    }.merge(GEOMETRY.to_h { |name, geometry| [name, geometry + %w(transform clip-path) + PAINT] }).freeze
    # Names a `style` declaration may set (never geometry, transform or clip-path).
    STYLE = (PAINT + TEXT + %w(stop-color stop-opacity)).freeze
    # Allowed children per context (anything else is dropped with its subtree).
    DRAWING = (%w(g defs title desc text use) + SHAPES).freeze
    CHILDREN = {
      root: DRAWING, g: DRAWING, defs: SHAPES + GRADIENTS + %w(clipPath), clip: SHAPES, gradient: %w(stop),
      text: %w(tspan), use: [], shape: [], none: []
    }.freeze

    NUM = /[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?/
    # lengths and viewBox: plain decimals only (no "5." and no exponent), which every browser parses the same way - the size checks must
    # see exactly the numbers the browser will use
    DECIMAL = /[+-]?(?:\d{1,7}(?:\.\d{1,10})?|\.\d{1,10})/   # bounded digits: no single-precision overflow in the browser's parser
    LENGTH = /\A(#{DECIMAL})(px|pt|pc|mm|cm|in|em|ex|%)?\z/
    ID = /\A[A-Za-z_][\w.-]{0,100}\z/
    REF = /\Aurl\(\s*#([A-Za-z_][\w.-]{0,100})\s*\)(?:\s+(\S.*))?\z/
    PATH_CHARS = /\A[MmZzLlHhVvCcSsQqTtAa0-9eE.,+\-\s]*\z/
    PATH_TOKEN = /[MmZzLlHhVvCcSsQqTtAa]|#{NUM}/
    TRANSFORM_ITEM = /\s*(matrix|translate|scale|rotate|skewX|skewY)\s*\(([^()]*)\)\s*,?/
    TRANSFORM_ARGS = { 'matrix' => [6], 'translate' => [1, 2], 'scale' => [1, 2], 'rotate' => [1, 3], 'skewX' => [1], 'skewY' => [1] }.freeze
    PX_PER_UNIT = { nil => 1.0, 'px' => 1.0, 'pt' => 4.0 / 3, 'pc' => 16.0, 'mm' => 96 / 25.4, 'cm' => 96 / 2.54, 'in' => 96.0 }.freeze
    KEYWORDS = {
      'fill-rule' => %w(nonzero evenodd), 'clip-rule' => %w(nonzero evenodd), 'stroke-linecap' => %w(butt round square),
      'stroke-linejoin' => %w(miter round bevel miter-clip arcs), 'display' => %w(inline block none),
      'visibility' => %w(visible hidden collapse), 'vector-effect' => %w(none non-scaling-stroke), 'text-anchor' => %w(start middle end),
      'dominant-baseline' => %w(auto alphabetic ideographic middle central mathematical hanging text-top text-bottom),
      'font-weight' => %w(normal bold bolder lighter 100 200 300 400 500 600 700 800 900), 'font-style' => %w(normal italic oblique),
      'gradientUnits' => %w(userSpaceOnUse objectBoundingBox), 'clipPathUnits' => %w(userSpaceOnUse objectBoundingBox),
      'spreadMethod' => %w(pad reflect repeat), 'version' => %w(1.0 1.1)
    }.freeze
    COLOR_NAMES = %w(aliceblue antiquewhite aqua aquamarine azure beige bisque black blanchedalmond blue blueviolet brown burlywood
                     cadetblue chartreuse chocolate coral cornflowerblue cornsilk crimson cyan darkblue darkcyan darkgoldenrod darkgray
                     darkgreen darkgrey darkkhaki darkmagenta darkolivegreen darkorange darkorchid darkred darksalmon darkseagreen
                     darkslateblue darkslategray darkslategrey darkturquoise darkviolet deeppink deepskyblue dimgray dimgrey dodgerblue
                     firebrick floralwhite forestgreen fuchsia gainsboro ghostwhite gold goldenrod gray green greenyellow grey honeydew
                     hotpink indianred indigo ivory khaki lavender lavenderblush lawngreen lemonchiffon lightblue lightcoral lightcyan
                     lightgoldenrodyellow lightgray lightgreen lightgrey lightpink lightsalmon lightseagreen lightskyblue lightslategray
                     lightslategrey lightsteelblue lightyellow lime limegreen linen magenta maroon mediumaquamarine mediumblue
                     mediumorchid mediumpurple mediumseagreen mediumslateblue mediumspringgreen mediumturquoise mediumvioletred
                     midnightblue mintcream mistyrose moccasin navajowhite navy oldlace olive olivedrab orange orangered orchid
                     palegoldenrod palegreen paleturquoise palevioletred papayawhip peachpuff peru pink plum powderblue purple
                     rebeccapurple red rosybrown royalblue saddlebrown salmon sandybrown seagreen seashell sienna silver skyblue
                     slateblue slategray slategrey snow springgreen steelblue tan teal thistle tomato turquoise violet wheat white
                     whitesmoke yellow yellowgreen none currentcolor transparent).to_set.freeze
    HEX = /\A#(?:\h{3}|\h{4}|\h{6}|\h{8})\z/
    RGB = /\Argba?\(\s*#{NUM}%?(?:\s*[,\s\/]\s*#{NUM}%?){2,3}\s*\)\z/
    FONT_FAMILY = /\A[\w\s,'"-]{1,200}\z/

    def self.call(bytes) = new(bytes).call

    def initialize(bytes)
      @bytes = bytes.to_s
    end

    def call
      doc = parse(prepare(@bytes))
      @out = Nokogiri::XML::Document.new
      @out.encoding = 'UTF-8'
      @elements = 1        # the root
      @ids = {}            # id -> output element
      @context_of = {}     # output element -> context it was placed in (:defs for direct children of defs)
      root = @out.create_element('svg')
      root.add_namespace_definition(nil, SVG_NS)
      @out.root = root
      copy_attributes(doc.root, root)
      check_root_size(root)
      copy_children(doc.root, root, :root, 1)
      resolve_references
      work = measure(root)
      raise Invalid, 'nothing displayable' if work.zero?

      svg = %(<?xml version="1.0" encoding="UTF-8"?>\n#{root.to_xml(encoding: 'UTF-8', save_with: Nokogiri::XML::Node::SaveOptions::AS_XML)})
      raise Invalid, 'too large after cleaning' if svg.bytesize > MAX_BYTES

      svg
    rescue Regexp::TimeoutError   # only if the app ever sets Regexp.timeout (it is nil today)
      raise Invalid, 'too complex'
    end

    private

    # ---- input and parsing ----------------------------------------------------------------------------------------------------------

    def prepare(bytes)
      raise Invalid, 'too large' if bytes.bytesize > MAX_BYTES

      s = bytes.b
      raise Invalid, 'compressed SVG (SVGZ) is not supported' if s.start_with?("\x1F\x8B".b)

      s = s.byteslice(3..) if s.start_with?("\xEF\xBB\xBF".b)
      raise Invalid, 'only UTF-8 is supported' if s.start_with?("\xFE\xFF".b, "\xFF\xFE".b) || s.include?("\x00".b)

      s = s.force_encoding(Encoding::UTF_8)
      raise Invalid, 'not valid UTF-8' unless s.valid_encoding?

      declaration = s[/\A<\?xml\b[^>]*\?>/]
      label = declaration && declaration[/\bencoding\s*=\s*["']([^"']*)["']/, 1]
      raise Invalid, 'only UTF-8 is supported' if label && !label.casecmp?('utf-8')

      if (m = PROLOG_DOCTYPE.match(s))
        s = m[:head] + m.post_match
      end
      raise Invalid, 'DOCTYPE or ENTITY declarations are not supported' if s.match?(/<!DOCTYPE|<!ENTITY/i)
      raise Invalid, 'too many elements' if s.scan(%r{<[^\s!?/>]}).length > MAX_RAW_ELEMENTS   # any element start, ASCII or not

      s
    end

    def parse(text)
      options = Nokogiri::XML::ParseOptions::STRICT | Nokogiri::XML::ParseOptions::NONET
      doc = Nokogiri::XML::Document.parse(text, nil, 'UTF-8', options)
      raise Invalid, 'DOCTYPE is not supported' if doc.internal_subset || doc.external_subset

      root = doc.root
      raise Invalid, 'not an SVG document' unless root && root.name == 'svg' && root.namespace&.href == SVG_NS

      doc
    rescue Nokogiri::XML::SyntaxError => e
      raise Invalid, "malformed XML (#{e.message.to_s.lines.first.to_s.strip[0, 120]})"
    end

    # ---- copy pass --------------------------------------------------------------------------------------------------------------------

    def svg_element?(node) = node.element? && node.namespace&.href == SVG_NS

    def copy_children(source, target, context, depth)
      source.children.each do |child|
        raise Invalid, 'entity references are not supported' if child.type == Nokogiri::XML::Node::ENTITY_REF_NODE
        next unless svg_element?(child) && CHILDREN.fetch(context).include?(child.name)

        copy_element(child, target, context, depth + 1)
      end
    end

    def copy_element(source, parent, parent_context, depth)
      raise Invalid, 'nested too deeply' if depth > MAX_DEPTH
      raise Invalid, 'too many elements' if (@elements += 1) > MAX_ELEMENTS

      name = source.name
      raise Invalid, 'too many gradient stops' if name == 'stop' && parent.element_children.size >= MAX_STOPS

      el = @out.create_element(name)
      parent.add_child(el)
      @context_of[el] = parent_context
      copy_attributes(source, el, inside_clip: parent_context == :clip)
      case name
      when 'title', 'desc' then el.add_child(@out.create_text_node(source.text.to_s[0, 1000]))
      when 'text', 'tspan' then copy_text(source, el, depth)
      when 'g' then copy_children(source, el, :g, depth)
      when 'defs' then copy_children(source, el, :defs, depth) unless parent_context == :defs
      when 'clipPath' then copy_children(source, el, :clip, depth)
      when *GRADIENTS then copy_children(source, el, :gradient, depth)
      end
    end

    def copy_text(source, el, depth)
      source.children.each do |child|
        raise Invalid, 'entity references are not supported' if child.type == Nokogiri::XML::Node::ENTITY_REF_NODE

        if child.text? || child.cdata?
          el.add_child(@out.create_text_node(child.content))
        elsif svg_element?(child) && child.name == 'tspan'
          copy_element(child, el, :text, depth + 1)
        end
      end
    end

    # Attributes by namespace + name; `style` declarations override attributes (last valid one wins); hrefs only on <use>.
    def copy_attributes(source, el, inside_clip: false)
      allowed = ATTRIBUTES.fetch(el.name, [])
      allowed -= %w(clip-path) if inside_clip
      values = {}
      hrefs = []
      source.attribute_nodes.each do |attr|
        ns = attr.namespace&.href
        if attr.name == 'href' && (ns.nil? || ns == XLINK_NS)
          hrefs << attr.value.to_s.strip
          next
        end
        next unless ns.nil?

        if attr.name == 'id'
          id = attr.value.to_s.strip
          next unless id.match?(ID)
          raise Invalid, "duplicate id #{id}" if @ids.key?(id)

          @ids[id] = el
          values['id'] = id
        elsif allowed.include?(attr.name) && (value = valid(attr.name, attr.value))
          values[attr.name] = value
        end
      end
      style_declarations(source['style']).each do |name, raw|
        next unless allowed.include?(name) && STYLE.include?(name)

        value = valid(name, raw)
        values[name] = value if value
      end
      if el.name == 'use'
        raise Invalid, 'conflicting href attributes' if hrefs.uniq.size > 1

        values['href'] = hrefs.first if hrefs.first&.match?(/\A#[A-Za-z_][\w.-]{0,100}\z/)
      end
      values.each { |name, value| el[name] = value }
    end

    def style_declarations(style)
      style.to_s.split(';').filter_map do |declaration|
        name, value = declaration.split(':', 2)
        next unless value

        [name.strip.downcase, value.sub(/\s*!\s*important\s*\z/i, '').strip]
      end
    end

    # ---- value grammars (nil = drop) ---------------------------------------------------------------------------------------------------

    def valid(name, raw)
      value = raw.to_s.strip
      return nil if value.empty? || value.length > 100_000

      ok =
        case name
        when 'd' then path?(value)
        when 'points' then numbers?(value, even: true)
        when 'transform', 'gradientTransform' then transform?(value)
        when 'viewBox' then view_box?(value)
        when 'preserveAspectRatio' then value.match?(/\A(?:none|x(?:Min|Mid|Max)Y(?:Min|Mid|Max))(?:\s+(?:meet|slice))?\z/)
        when 'fill', 'stroke' then paint?(value, refs: true)
        when 'color', 'stop-color' then paint?(value, refs: false)
        when 'clip-path' then value == 'none' || value.match?(REF) && value.match(REF)[2].nil?
        when 'stroke-dasharray' then value == 'none' || dash_array?(value)
        when 'fill-opacity', 'stroke-opacity', 'opacity', 'stop-opacity', 'offset' then fraction?(value)
        when 'stroke-width', 'font-size' then length?(value, min: 0, max: 10_000)
        when 'stroke-miterlimit' then length?(value, min: 0, max: 10_000, units: false)
        when 'letter-spacing' then length?(value, min: -10_000, max: 10_000)
        when 'x', 'y', 'dx', 'dy' then lengths?(value)
        when 'font-family' then value.match?(FONT_FAMILY)
        when *KEYWORDS.keys then KEYWORDS[name].include?(value)
        else length?(value)   # geometry: width height rx ry cx cy r x1 y1 x2 y2 fx fy fr stroke-dashoffset
        end
      ok ? value : nil
    end

    def number_ok?(text)
      v = Float(text, exception: false)
      v&.finite? && v.abs <= MAX_NUMBER
    end

    def length?(value, min: -MAX_NUMBER, max: MAX_NUMBER, units: true)
      m = LENGTH.match(value)
      return false unless m && (units || m[2].nil?) && number_ok?(m[1])

      m[1].to_f.between?(min, max)
    end

    def lengths?(value)
      items = value.split(/[\s,]+/)
      items.size.between?(1, 1000) && items.all? { |item| length?(item) }
    end

    def numbers?(value, even: false)
      items = value.strip.split(/[\s,]+/).reject(&:empty?)
      return false if items.empty? || (even && items.size.odd?)

      items.all? { |item| item.match?(/\A#{NUM}\z/) && number_ok?(item) }
    end

    def fraction?(value)
      m = /\A(#{NUM})(%)?\z/.match(value)
      m && number_ok?(m[1]) && m[1].to_f.between?(0, m[2] ? 100 : 1)
    end

    def dash_array?(value)
      items = value.split(/[\s,]+/).reject(&:empty?)
      items.size.between?(1, 16) && items.all? { |item| length?(item, min: 0) } && items.sum(&:to_f).positive?
    end

    def path?(value)
      return false unless value.match?(PATH_CHARS)

      value.scan(PATH_TOKEN).all? { |token| token.match?(/\A[A-Za-z]\z/) || number_ok?(token) }
    end

    def transform?(value)
      items = value.scan(TRANSFORM_ITEM)
      return false if items.empty? || items.size > 8 || value.gsub(TRANSFORM_ITEM, '').strip != ''

      items.all? do |function, args|
        list = args.strip.split(/[\s,]+/).reject(&:empty?)
        TRANSFORM_ARGS[function].include?(list.size) && list.all? { |a| a.match?(/\A#{NUM}\z/) && number_ok?(a) }
      end
    end

    def list(value) = value.to_s.split(/[\s,]+/).reject(&:empty?)   # the one tokenizer for number lists (validation and sizing)

    VIEW_BOX = /\A#{DECIMAL}(?:(?:\s+|\s*,\s*)#{DECIMAL}){3}\z/   # exactly four numbers, single separators (as browsers parse it)

    def view_box?(value)
      return false unless value.match?(VIEW_BOX)

      items = list(value)
      # width/height >= 0.001: browsers compute in single precision, so denormal-sized boxes would not scale the way we compute here
      items.size == 4 && items.all? { |a| a.match?(/\A#{DECIMAL}\z/) && number_ok?(a) } && items[2].to_f >= 1e-3 && items[3].to_f >= 1e-3
    end

    def color?(value)
      COLOR_NAMES.include?(value.downcase) || value.match?(HEX) || (value.match?(RGB) && value.scan(NUM).all? { |n| number_ok?(n) })
    end

    def paint?(value, refs:)
      return color?(value) unless (m = REF.match(value))

      refs && (m[2].nil? || color?(m[2]))
    end

    # ---- root size ----------------------------------------------------------------------------------------------------------------------

    def check_root_size(root)
      sides = %w(width height).map do |name|
        m = root[name] && LENGTH.match(root[name])
        next nil unless m

        unless PX_PER_UNIT.key?(m[2])   # %, em, ex: relative to the page -> treated as absent
          root.remove_attribute(name)
          next nil
        end
        px = m[1].to_f * PX_PER_UNIT[m[2]]
        raise Invalid, 'figure too large' unless px.positive? && px <= MAX_SIDE

        px
      end
      box = root['viewBox'] && list(root['viewBox']).map(&:to_f)
      # Chromium lays out in 1/64 px units: round a given side UP to that grid before deriving the other one from it
      width, height = sides.map { |v| v && (v * 64).ceil / 64.0 }
      # the size a browser derives: a missing side follows the viewBox aspect ratio (or is the viewBox size when both are missing)
      if box
        width ||= height ? height * box[2] / box[3] : box[2]
        height ||= sides[0] ? width * box[3] / box[2] : box[3]
      end
      raise Invalid, 'figure too large' unless [width, height].compact.all?(&:finite?)   # e.g. a derived side from a tiny viewBox

      # Browsers approximate the aspect ratio (Chromium: a continued fraction) and round sizes to 1/64 px, so an auto-sized <img> can
      # come out a little larger than the exact numbers. Sub-pixel sides (where that rounding dominates) are refused; the caps are applied
      # with a 2 % + 1 px margin, in whole pixels. These are coarse rendering-cost bounds; the painted area in Notes is also bounded by
      # CSS (max-width 100%, max-height 80vh) and a top-level view by the window.
      raise Invalid, 'figure too small' if [width, height].compact.any? { |v| v < 1 }

      width, height = [width, height].map { |v| v && ((v * 1.02) + 1).ceil }   # a missing side stays missing (browser default 300 x 150)
      raise Invalid, 'figure too large' if [width, height].compact.any? { |v| v > MAX_SIDE }
      raise Invalid, 'figure too large' if width && height && width * height > MAX_AREA
    end

    # ---- references and budgets ---------------------------------------------------------------------------------------------------

    def target(value, names)
      m = value && REF.match(value)
      el = m && @ids[m[1]]
      el if el && names.include?(el.name)
    end

    # fill/stroke -> a kept gradient (else the fallback color, else dropped); clip-path -> a kept clipPath; then <use> -> a plain shape that is
    # a direct child of <defs> and carries no reference itself (else the <use> is dropped).
    def resolve_references
      @out.root.traverse do |el|
        next unless el.element?

        %w(fill stroke).each do |name|
          next unless el[name] && (m = REF.match(el[name]))
          next if target(el[name], GRADIENTS)

          m[2] ? el[name] = m[2] : el.remove_attribute(name)
        end
        el.remove_attribute('clip-path') if el['clip-path'] && el['clip-path'] != 'none' && !target(el['clip-path'], %w(clipPath))
      end
      uses = []
      @out.root.traverse { |el| uses << el if el.element? && el.name == 'use' }
      uses.each do |use|
        shape = use['href'] && @ids[use['href'].delete_prefix('#')]
        eligible = shape && SHAPES.include?(shape.name) && @context_of[shape] == :defs &&
                   %w(fill stroke clip-path).none? { |name| shape[name].to_s.start_with?('url(') }
        use.remove unless eligible
      end
    end

    def geometry_cost(el)
      return el['d'].to_s.scan(PATH_TOKEN).size if el.name == 'path'
      return el['points'].to_s.split(/[\s,]+/).reject(&:empty?).size if el.name.start_with?('poly')

      GEOMETRY.fetch(el.name, []).count { |name| el[name] }
    end

    # One walk carrying the inherited gradient paint and clip cost; definitions are costed once by id and never expanded.
    def measure(root)
      @cost = {}
      work = walk(root, fill: nil, stroke: nil, clip: 0)
      raise Invalid, 'too complex' if work > MAX_WORK

      work
    end

    def cost_of(el)
      @cost[el] ||=
        case el.name
        when 'clipPath' then el.element_children.sum { |child| geometry_cost(child) }
        when *GRADIENTS then el.element_children.size
        else geometry_cost(el)
        end
    end

    def walk(el, fill:, stroke:, clip:)
      fill = paint_cost(el['fill'], fill)
      stroke = paint_cost(el['stroke'], stroke)
      clip += (c = target(el['clip-path'], %w(clipPath))) ? cost_of(c) : 0
      return 0 if %w(defs clipPath title desc).include?(el.name) || GRADIENTS.include?(el.name)

      own =
        case el.name
        when *SHAPES then cost_of(el)
        when 'use' then cost_of(@ids.fetch(el['href'].delete_prefix('#')))
        when 'text', 'tspan' then 1
        else 0
        end
      own += fill.to_i + stroke.to_i + clip if own.positive?
      total = own
      el.element_children.each do |child|
        total += walk(child, fill: fill, stroke: stroke, clip: clip)
        raise Invalid, 'too complex' if total > MAX_WORK
      end
      total
    end

    # Effective gradient cost of a fill/stroke: an own value replaces the inherited one (a color -> no gradient work).
    def paint_cost(value, inherited)
      return inherited if value.nil?

      (g = target(value, GRADIENTS)) ? cost_of(g) : nil
    end
  end
end
