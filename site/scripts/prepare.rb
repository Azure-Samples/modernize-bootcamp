require "cgi"
require "digest"
require "fileutils"
require "json"
require "kramdown"
require "kramdown-parser-gfm"
require "nokogiri"
require "pathname"
require "uri"
require "yaml"

module BootcampSite
  ROOT = File.expand_path("../..", __dir__)
  REPOSITORY = "https://github.com/Azure-Samples/modernize-bootcamp"

  class Builder
    attr_reader :pages, :assets, :baseurl, :root, :destination

    def initialize(root: ROOT, baseurl: "")
      raise ArgumentError, "baseurl must be empty or a /prefixed path without a trailing slash" unless
        baseurl.empty? || baseurl.match?(%r{\A/[^?#]+[^/]\z})

      @root = root
      @baseurl = baseurl
      @site = File.join(root, "site")
      @destination = File.join(@site, ".generated")
      @pages = YAML.safe_load_file(File.join(@site, "content.yml")).fetch("pages")
      @routes = pages.to_h { |page| [page.fetch("source"), page.fetch("route")] }
      @routes.merge!("labs/" => "/getting-started/", "docs/" => "/references/")
      @assets = []
    end

    def prepare
      @assets = []
      @written = []
      FileUtils.mkdir_p(destination)
      templates = File.join(@site, "templates")
      Dir.glob(File.join(templates, "**", "*"), File::FNM_DOTMATCH).select { |path| File.file?(path) }.each do |path|
        relative = Pathname.new(path).relative_path_from(Pathname.new(templates)).to_s
        write(relative, File.read(path, encoding: "UTF-8"))
      end
      config = YAML.safe_load_file(File.join(@site, "_config.yml"))
      config["baseurl"] = baseurl
      write("_config.yml", YAML.dump(config))
      write("_data/challenges.yml", YAML.dump(challenges))
      pages.each do |page|
        html = render(File.read(File.join(root, page.fetch("source")), encoding: "UTF-8"), page)
        metadata = page.reject { |key, _| key == "summary" || key == "route" }
        metadata.merge!("layout" => page.fetch("layout", "lesson"),
                        "permalink" => page.fetch("route"), "render_with_liquid" => false)
        if page["parent"] == "Challenges"
          index = challenges.index(page)
          metadata["previous"] = challenges[index - 1] if index.positive?
          metadata["next"] = challenges[index + 1]
        end
        write("pages/#{page.fetch('source').tr('/', '_').sub(/\.md\z/i, '.html')}",
              "#{YAML.dump(metadata)}---\n#{html}")
      end
      manifest = { "routes" => pages.map { |page| page.fetch("route") } + ["/challenges/", "/references/"],
                   "assets" => assets.uniq.sort }
      write("build-manifest.json", JSON.pretty_generate(manifest))
      remove_stale_files
      puts "Prepared #{pages.length} source pages and #{assets.uniq.length} referenced assets (baseurl: #{baseurl.inspect})."
    end

    def challenges
      pages.select { |page| page["parent"] == "Challenges" }
    end

    def render(markdown, page)
      html = Kramdown::Document.new(enable_html_markdown(markdown), input: "GFM",
                                   syntax_highlighter: "rouge", parse_block_html: false).to_html
      document = Nokogiri::HTML.fragment(html)
      document.css("a[href], img[src]").each do |node|
        attribute = node.name == "img" ? "src" : "href"
        node[attribute] = rewrite_url(node[attribute], page.fetch("source"))
      end
      document.css("img").each { |image| image["loading"] = "lazy" }
      style_plain_code_blocks(document)
      add_heading_aliases(document)
      style_callouts(document)
      document.at_css("h1")&.remove if page["layout"] == "home"
      add_contents(document) unless page["layout"] == "home"
      document.to_html
    end

    def rewrite_url(value, source)
      path, suffix = value.match(/\A([^?#]*)(.*)\z/m).captures
      return value if path.empty?

      prefix = "#{REPOSITORY}/blob/main/"
      if path.start_with?(prefix)
        relative = URI::DEFAULT_PARSER.unescape(path.delete_prefix(prefix))
        return "#{baseurl}#{@routes.fetch(relative)}#{suffix}" if @routes.key?(relative)
        return value
      end
      return value if path.match?(%r{\A(?:[a-z][a-z0-9+.-]*:|//)}i)

      resolved = Pathname.new(File.dirname(source)).join(URI::DEFAULT_PARSER.unescape(path)).cleanpath.to_s
      resolved = "#{resolved}/" if path.end_with?("/") && !resolved.end_with?("/")
      raise "Reference escapes the repository: #{source}: #{value}" if
        resolved.start_with?("../") || Pathname.new(resolved).absolute?

      return "#{baseurl}#{@routes.fetch(resolved)}#{suffix}" if @routes.key?(resolved)

      absolute = File.join(root, resolved)
      raise "Missing local reference in #{source}: #{value}" unless File.exist?(absolute)

      if File.file?(absolute) && resolved.match?(/\.(?:png|jpe?g|gif|svg|webp)\z/i)
        raise "Asset resolves outside the repository: #{resolved}" unless
          File.realpath(absolute).start_with?("#{File.realpath(root)}#{File::SEPARATOR}")

        output = "assets/content/#{resolved}"
        target = File.join(destination, output)
        FileUtils.mkdir_p(File.dirname(target))
        FileUtils.cp(absolute, target) unless File.exist?(target) && File.binread(target) == File.binread(absolute)
        assets << output
        encoded = output.split("/").map { |part| CGI.escape(part).gsub("+", "%20") }.join("/")
        "#{baseurl}/#{encoded}#{suffix}"
      else
        type = File.directory?(absolute) ? "tree" : "blob"
        encoded = resolved.split("/").map { |part| CGI.escape(part).gsub("+", "%20") }.join("/")
        "#{REPOSITORY}/#{type}/main/#{encoded}#{suffix}"
      end
    end

    def fingerprint
      inputs = pages.map { |page| File.join(root, page.fetch("source")) }
      inputs += Dir.glob(File.join(@site, "templates", "**", "*"), File::FNM_DOTMATCH).select { |path| File.file?(path) }
      inputs += %w[_config.yml content.yml].map { |name| File.join(@site, name) }
      inputs += assets.uniq.map { |path| File.join(root, path.delete_prefix("assets/content/")) }
      Digest::SHA256.hexdigest(inputs.sort.map { |path| "#{path}:#{File.stat(path).mtime.to_f}:#{File.size(path)}" }.join("\n"))
    end

    private

    def enable_html_markdown(markdown)
      fence = nil
      markdown.lines.map do |line|
        match = line.match(/\A {0,3}(`{3,}|~{3,})/)
        if fence
          fence = nil if match && match[1][0] == fence[0] && match[1].length >= fence.length &&
                         line.sub(match[0], "").strip.empty?
          next line
        end
        if match
          fence = match[1]
          next line
        end
        # GitHub renders Markdown in these HTML blocks; Kramdown requires explicit attributes.
        line.sub(/\A( {0,3})<(details|summary|table|thead|tbody|tr|td|th)(\s[^>]*|)>/i) do
          indent, tag, attributes = Regexp.last_match.captures
          mode = tag.downcase == "summary" ? "0" : "1"
          attributes.match?(/\bmarkdown\s*=/i) ? Regexp.last_match[0] :
            "#{indent}<#{tag}#{attributes} markdown=\"#{mode}\">"
        end
      end.join
    end

    def write(path, content)
      @written ||= []
      @written << path
      target = File.join(destination, path)
      FileUtils.mkdir_p(File.dirname(target))
      File.write(target, content) unless File.exist?(target) && File.read(target, encoding: "UTF-8") == content
    end

    def remove_stale_files
      retained = (@written + assets).uniq
      Dir.glob(File.join(destination, "**", "*"), File::FNM_DOTMATCH).each do |path|
        next unless File.file?(path)
        relative = Pathname.new(path).relative_path_from(Pathname.new(destination)).to_s
        File.delete(path) unless retained.include?(relative)
      end
    end

    def style_plain_code_blocks(document)
      document.css("pre > code").each do |code|
        next if code.ancestors.any? { |node| node["class"].to_s.split.include?("highlighter-rouge") }

        pre = code.parent
        wrapper = Nokogiri::XML::Node.new("div", document.document)
        wrapper["class"] = "highlighter-rouge"
        highlight = Nokogiri::XML::Node.new("div", document.document)
        highlight["class"] = "highlight"
        pre["class"] = (pre["class"].to_s.split + ["highlight"]).uniq.join(" ")
        pre.add_previous_sibling(wrapper)
        wrapper.add_child(highlight)
        highlight.add_child(pre)
      end
    end

    def add_heading_aliases(document)
      used = document.css("[id]").map { |node| node["id"] }
      counts = Hash.new(0)
      document.css("h1, h2, h3, h4, h5, h6").each do |heading|
        slug = heading.text.downcase.gsub(/[^\p{L}\p{N}_\- ]/, "").tr(" ", "-")
        count = counts[slug]
        counts[slug] += 1
        slug = "#{slug}-#{count}" if count.positive?
        next if slug.empty? || used.include?(slug)
        marker = Nokogiri::XML::Node.new("span", document.document)
        marker["id"] = slug
        marker["class"] = "heading-alias"
        heading.add_previous_sibling(marker)
        used << slug
      end
    end

    def style_callouts(document)
      document.css("blockquote").each do |quote|
        paragraph = quote.at_css("p")
        next unless paragraph
        marker = paragraph.children.first
        next unless marker&.text? && marker.text.match?(/\A\s*\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]/)
        kind = marker.text.match(/\[!([A-Z]+)\]/)[1]
        marker.content = marker.text.sub(/\A\s*\[![A-Z]+\]\s*/, "")
        quote["class"] = "callout callout-#{kind.downcase}"
        label = Nokogiri::XML::Node.new("p", document.document)
        label["class"] = "callout-title"
        label.content = kind.capitalize
        quote.prepend_child(label)
      end
    end

    def add_contents(document)
      headings = document.css("h2[id]")
      return if headings.empty?
      contents = Nokogiri::XML::Node.new("details", document.document)
      contents["class"] = "page-contents"
      summary = Nokogiri::XML::Node.new("summary", document.document)
      summary.content = "On this page"
      contents.add_child(summary)
      list = Nokogiri::XML::Node.new("ul", document.document)
      headings.each do |heading|
        item = Nokogiri::XML::Node.new("li", document.document)
        link = Nokogiri::XML::Node.new("a", document.document)
        link["href"] = "##{heading['id']}"
        link.content = heading.text
        item.add_child(link)
        list.add_child(item)
      end
      contents.add_child(list)
      first_heading = document.at_css("h1")
      first_heading ? first_heading.add_next_sibling(contents) : document.prepend_child(contents)
    end
  end
end

if $PROGRAM_NAME == __FILE__
  BootcampSite::Builder.new(baseurl: ARGV.fetch(0, "")).prepare
end
