require_relative "prepare"
require_relative "validate"

baseurl = ARGV.fetch(0, "")
builder = BootcampSite::Builder.new(baseurl: baseurl)
builder.prepare
output = File.join(BootcampSite::ROOT, "site", "_site")
success = system("bundle", "exec", "jekyll", "build", "--source", builder.destination,
                 "--destination", output, "--disable-disk-cache", "--trace")
abort "Jekyll build failed." unless success

BootcampSite::Validator.new(output: output, manifest: File.join(builder.destination, "build-manifest.json"),
                           baseurl: baseurl).validate
