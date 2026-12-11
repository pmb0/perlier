#: Operator chains
#: A chain of the same operator breaks as one: every operator ends its line.
my $name = $options{server_name} // $ENV{SENTRY_SERVER_NAME} // hostname() // 'unknown';
return 1 if $event->{level} eq 'fatal' && !$self->{options}{ignore_fatal} && $self->is_enabled;
