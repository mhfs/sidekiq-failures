source 'https://rubygems.org'

# Specify your gem's dependencies in sidekiq-failures.gemspec
gemspec

gem 'sidekiq', ENV['SIDEKIQ_VERSION'] if ENV['SIDEKIQ_VERSION']

# The test suite uses the mocks bundled with Minitest 5.
gem 'minitest', '< 6'

# Sidekiq 4/5's web UI requires rack/file, which was removed in Rack 3.
if ['~> 4.2', '~> 5.2'].include?(ENV['SIDEKIQ_VERSION'])
  gem 'rack', '< 3'
end

# to test Pro-specific functionality, set SIDEKIQ_PRO_CREDS on `bundle install`
# and SIDEKIQ_PRO_VERSION on `bundle install` and `rake test`
source "https://#{ENV['SIDEKIQ_PRO_CREDS']}@enterprise.contribsys.com/" do    
    gem 'sidekiq-pro', ENV['SIDEKIQ_PRO_VERSION'] if ENV['SIDEKIQ_PRO_VERSION']
end if ENV['SIDEKIQ_PRO_VERSION']