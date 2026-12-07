require "json"
require "nokogiri"
require "pathname"
require "uri"

module BootcampSite
  class Validator
    def initialize(output:, manifest:, baseurl: "")
      @output = output
      @manifest = JSON.parse(File.read(manifest))
      @baseurl = baseurl
    end

    def validate
      errors = []
      documents = Dir.glob(File.join(@output, "**", "*.html")).to_h do |file|
        [file, Nokogiri::HTML(File.read(file, encoding: "UTF-8"))]
      end
      @manifest.fetch("routes").each do |route|
        file = File.join(@output, route.delete_prefix("/"), "index.html")
        errors << "Expected page is missing: #{route}" unless documents.key?(file)
      end
      documents.each do |file, document|
        ids = document.css("[id]").map { |node| node["id"] }
        duplicates = ids.tally.select { |_, count| count > 1 }.keys
        errors << "Duplicate heading/element IDs in #{relative(file)}: #{duplicates.join(', ')}" unless duplicates.empty?
        document.css("a[href], img[src], script[src], link[href]").each do |node|
          value = node[node.key?("src") ? "src" : "href"]
          next if value.match?(%r{\A(?:[a-z][a-z0-9+.-]*:|//)}i)
          path, suffix = value.match(/\A([^?#]*)(.*)\z/m).captures
          fragment = suffix.split("#", 2)[1]
          if path.start_with?("/")
            unless @baseurl.empty? || path.start_with?("#{@baseurl}/")
              errors << "Link misses project baseurl in #{relative(file)}: #{value}"
              next
            end
            target = File.join(@output, URI::DEFAULT_PARSER.unescape(path.delete_prefix(@baseurl).delete_prefix("/")))
          elsif path.empty?
            target = file
          else
            target = File.expand_path(URI::DEFAULT_PARSER.unescape(path), File.dirname(file))
          end
          target = File.join(target, "index.html") if File.directory?(target)
          unless File.file?(target)
            errors << "Broken local link in #{relative(file)}: #{value}"
            next
          end
          if fragment && !fragment.empty? && documents.key?(target)
            decoded = URI::DEFAULT_PARSER.unescape(fragment)
            errors << "Missing fragment in #{relative(file)}: #{value}" unless
              documents.fetch(target).css("[id]").any? { |element| element["id"] == decoded }
          end
        end
      end
      @manifest.fetch("assets").each do |asset|
        errors << "Missing referenced asset: #{asset}" unless File.file?(File.join(@output, asset))
      end
      emitted_assets = Dir.glob(File.join(@output, "assets", "content", "**", "*")).select { |path| File.file?(path) }
      unexpected_assets = emitted_assets.map { |path| relative(path) } - @manifest.fetch("assets")
      errors << "Unapproved content assets: #{unexpected_assets.join(', ')}" unless unexpected_assets.empty?
      allowed_html = @manifest.fetch("routes").map { |route| "#{route.delete_prefix('/')}index.html" } + ["404.html"]
      unexpected_pages = documents.keys.map { |path| relative(path) } - allowed_html
      errors << "Unexpected pages: #{unexpected_pages.join(', ')}" unless unexpected_pages.empty?
      search_file = File.join(@output, "assets", "js", "search-data.json")
      if File.file?(search_file)
        search = JSON.parse(File.read(search_file))
        urls = search.values.map { |item| item.fetch("url") }
        @manifest.fetch("routes").each do |route|
          errors << "Page missing from search index: #{route}" unless urls.any? { |url| URI.parse(url).path == "#{@baseurl}#{route}" }
        end
      else
        errors << "Search index is missing."
      end
      raise "Website validation failed:\n#{errors.uniq.join("\n")}" unless errors.empty?
      puts "Validated #{documents.length} pages, all local links/fragments, #{@manifest.fetch('assets').length} assets, and search coverage at #{@baseurl.inspect}."
    end

    private

    def relative(path)
      Pathname.new(path).relative_path_from(Pathname.new(@output)).to_s
    end
  end
end
