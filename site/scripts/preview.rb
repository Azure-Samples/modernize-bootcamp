require_relative "prepare"
require "jekyll"

$stdout.sync = true
builder = BootcampSite::Builder.new
builder.prepare
fingerprint = builder.fingerprint
config_path = File.join(BootcampSite::ROOT, "site", "_config.yml")
config_digest = Digest::SHA256.file(config_path).hexdigest
Thread.abort_on_exception = true
Thread.new do
  loop do
    sleep 1
    updated = BootcampSite::Builder.new
    # Include assets discovered during the previous preparation.
    updated.assets.concat(builder.assets)
    updated_fingerprint = updated.fingerprint
    next if updated_fingerprint == fingerprint

    updated.prepare
    puts "Source changes prepared. Refresh your browser after Jekyll rebuilds."
    updated_config_digest = Digest::SHA256.file(config_path).hexdigest
    if updated_config_digest != config_digest
      warn "Jekyll configuration changed. Restart the site container to apply configuration changes."
      config_digest = updated_config_digest
    end
    builder = updated
    fingerprint = builder.fingerprint
  end
end

options = Jekyll.configuration("source" => builder.destination,
                               "config" => File.join(builder.destination, "_config.yml"), "baseurl" => "",
                               "destination" => File.join(BootcampSite::ROOT, "site", "_site"),
                               "host" => "0.0.0.0", "port" => 4000, "force_polling" => true,
                               "serving" => true, "watch" => true, "disable_disk_cache" => true)
Jekyll::Commands::Build.process(options)
Jekyll::Commands::Serve.process(options)
