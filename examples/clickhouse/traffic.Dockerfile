# The image of the traffic service of compose.yml: Ruby, with the gems that Semantic Logger needs.
# Semantic Logger itself is not installed: compose.yml mounts the lib directory of this checkout, so the
# traffic is sent by the code being worked on.
FROM ruby:3.4-slim
RUN gem install --no-document concurrent-ruby -v '~> 1.0' && gem install --no-document logger -v '~> 1.5'
