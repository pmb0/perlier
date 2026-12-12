#: Operator chains
my $name = $options{server_name} // $ENV{APP_SERVER_NAME} // hostname() // 'unknown';
return 1 if $event->{level} eq 'fatal' && !$self->{options}{ignore_fatal} && $self->is_enabled;
