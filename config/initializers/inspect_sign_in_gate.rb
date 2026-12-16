# frozen_string_literal: true

require Rails.root.join('lib/middleware/inspect_sign_in_gate')

# Before the logger, cookies, session and router: a request turned away here never reaches them.
Rails.application.config.middleware.insert_before(Rails::Rack::Logger, InspectSignInGate)
