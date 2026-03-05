require_relative "lib/symphony/version"

Gem::Specification.new do |spec|
  spec.name = "symphony"
  spec.version = Symphony::VERSION
  spec.authors = ["Jake Moffatt"]
  spec.summary = "A daemon that polls Linear for issues and runs coding agents against them"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1"

  spec.files = Dir["lib/**/*.rb", "bin/*"]
  spec.bindir = "bin"
  spec.executables = ["symphony"]

  spec.add_dependency "liquid", "~> 5.0"
  spec.add_dependency "listen", "~> 3.0"
  spec.add_dependency "sinatra", "~> 4.0"
  spec.add_dependency "puma", "~> 6.0"
  spec.add_dependency "rackup"

  spec.add_development_dependency "rspec", "~> 3.0"
  spec.add_development_dependency "webmock", "~> 3.0"
end
