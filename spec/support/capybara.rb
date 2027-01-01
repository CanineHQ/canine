require "capybara/cuprite"

# Register under a custom name so Rails' `driven_by` doesn't overwrite our
# options with its built-in `:cuprite` driver registration (which resets
# `process_timeout` back to Ferrum's 10s default).
Capybara.register_driver(:cuprite_custom) do |app|
  Capybara::Cuprite::Driver.new(
    app,
    window_size: [ 1200, 800 ],
    headless: !ENV["HEADLESS"].in?(%w[n 0 no false]),
    process_timeout: 30,
    timeout: 10,
    inspector: true,
    browser_options: ENV["CI"] ? { "no-sandbox" => nil } : {}
  )
end

Capybara.default_driver = :cuprite_custom
Capybara.javascript_driver = :cuprite_custom
Capybara.default_max_wait_time = 5
