require "minitest/autorun"
require "tmpdir"
require_relative "../scripts/prepare"

class ContentTest < Minitest::Test
  def setup
    @root = Dir.mktmpdir("bootcamp-site-test")
    FileUtils.mkdir_p(File.join(@root, "site"))
    @pages = [
      { "source" => "labs/README.md", "route" => "/getting-started/" },
      { "source" => "labs/day-1/01-assesment/Readme.md", "route" => "/challenges/01-assess/" }
    ]
    File.write(File.join(@root, "site", "content.yml"), YAML.dump("pages" => @pages))
    @builder = BootcampSite::Builder.new(root: @root, baseurl: "/modernize-bootcamp")
    @source = "labs/day-2/06-deploy-code-with-github-actions/README.md"
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_published_readme_links_preserve_fragments_queries_and_casing
    assert_equal "/modernize-bootcamp/challenges/01-assess/?view=all#scope",
                 @builder.rewrite_url("../../day-1/01-assesment/Readme.md?view=all#scope", @source)
    assert_equal "/modernize-bootcamp/getting-started/#-prerequisites",
                 @builder.rewrite_url("../../README.md#-prerequisites", @source)
    assert_equal "/modernize-bootcamp/getting-started/",
                 @builder.rewrite_url("#{BootcampSite::REPOSITORY}/blob/main/labs/README.md", @source)
  end

  def test_nested_and_cross_lab_images_are_copied_and_encoded
    asset = "labs/day-1/01-assesment/images/architecture diagram.svg"
    create_file(asset, "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>")
    result = @builder.rewrite_url("../../day-1/01-assesment/images/architecture%20diagram.svg", @source)
    assert_equal "/modernize-bootcamp/assets/content/labs/day-1/01-assesment/images/architecture%20diagram.svg", result
    assert_equal File.read(File.join(@root, asset)),
                 File.read(File.join(@builder.destination, "assets", "content", asset))
  end

  def test_unpublished_resources_stay_github_links
    create_file("assets/scripts/setup.ps1", "Write-Host 'setup'")
    assert_equal "#{BootcampSite::REPOSITORY}/blob/main/assets/scripts/setup.ps1",
                 @builder.rewrite_url("../../../assets/scripts/setup.ps1", @source)
    assert_equal "https://example.com/page#section", @builder.rewrite_url("https://example.com/page#section", @source)
    assert_equal "mailto:help@example.com", @builder.rewrite_url("mailto:help@example.com", @source)
  end

  def test_missing_references_and_repository_escapes_fail_explicitly
    assert_raises(RuntimeError) { @builder.rewrite_url("./images/missing.png", @source) }
    assert_raises(RuntimeError) { @builder.rewrite_url("../../../../outside.png", @source) }
  end

  def test_code_and_liquid_examples_are_not_rewritten
    markdown = "# Example\n\n```powershell\n[link](./missing.md)\n{{ example }}\n{% example %}\n```\n"
    document = Nokogiri::HTML.fragment(@builder.render(markdown, { "source" => @source }))
    assert_includes document.at_css("pre").text, "[link](./missing.md)"
    assert_includes document.at_css("pre").text, "{{ example }}"
    assert_includes document.at_css("pre").text, "{% example %}"
    assert_empty document.css("a[href='./missing.md']")
  end

  def test_callouts_details_tables_and_prerequisites_alias
    markdown = "# Setup\n\n## ✅ Prerequisites\n\n> [!IMPORTANT] Keep **human review**.\n\n" \
               "| Tool | Use |\n| --- | --- |\n| Git | Source |\n\n" \
               "<details>\n<summary>More</summary>\n\nKeep this text.\n\n</details>\n"
    document = Nokogiri::HTML.fragment(@builder.render(markdown, { "source" => @source }))
    assert document.at_css(".callout-important")
    assert_equal "human review", document.at_css(".callout strong").text
    assert document.css("[id]").any? { |node| node["id"] == "-prerequisites" }
    assert_equal "Git", document.at_css("table tbody td").text
    assert document.css("details summary").any? { |node| node.text.strip == "More" }
  end

  def test_fenced_commands_in_html_tables_and_details_are_rendered
    markdown = "<table width=\"100%\">\n<tr>\n<td>\n<details>\n<summary>Bash</summary>\n\n" \
               "```bash\necho hello\n```\n\n</details>\n</td>\n</tr>\n</table>\n"
    document = Nokogiri::HTML.fragment(@builder.render(markdown, { "source" => @source }))
    assert_equal "Bash", document.at_css("table details summary").text.strip
    assert_includes document.at_css("table details pre").text, "echo hello"
    assert_equal 1, document.css("table details pre").length
  end

  def test_plain_prompts_get_copyable_theme_wrappers_without_changing_text
    prompt = "Scan the app and create a Dockerfile.\n\nKeep <settings> & {{ examples }} unchanged.\n"
    ["text", ""].each do |language|
      markdown = "```#{language}\n#{prompt}```\n\n```powershell\nGet-Date\n```\n"
      document = Nokogiri::HTML.fragment(@builder.render(markdown, { "source" => @source }))
      blocks = document.css("div.highlighter-rouge")
      assert_equal 2, blocks.length
      assert_equal prompt, blocks.first.at_css("div.highlight > pre.highlight > code").text
      assert_empty document.css(".highlighter-rouge .highlighter-rouge")
      assert_includes blocks.last.at_css("code").text, "Get-Date"
    end
  end

  def test_same_page_and_fragment_only_links_stay_local
    assert_equal "#section", @builder.rewrite_url("#section", @source)
    assert_equal "?view=all#section", @builder.rewrite_url("?view=all#section", @source)
  end

  def test_deleted_templates_do_not_survive_a_rebuild
    @pages.each { |page| create_file(page.fetch("source"), "# Instructions\n") }
    create_file("site/_config.yml", "title: Test\n")
    create_file("site/templates/retired.html", "<h1>Retired</h1>\n")
    @builder.prepare
    staged = File.join(@builder.destination, "retired.html")
    assert File.exist?(staged)
    File.delete(File.join(@root, "site", "templates", "retired.html"))
    @builder.prepare
    refute File.exist?(staged)
  end

  private

  def create_file(path, content)
    target = File.join(@root, path)
    FileUtils.mkdir_p(File.dirname(target))
    File.write(target, content)
  end
end
