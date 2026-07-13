import Config

# Unify all output: every line gets a timestamp, level, and a single newline.
config :logger, :default_formatter,
  format: "$time [$level] $message\n"

# Show device status and gear changes, but keep the per-report firehose quiet.
# Set this to :debug to see every raw HID report and gear-decode when troubleshooting.
config :logger, level: :info
