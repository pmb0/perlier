#: Method chains
#: Short chains stay together; long ones put each call on its own line.
my $tx = $self->ua->post($url, {'Content-Type' => 'application/json'}, json => $payload)->result;
my $json = $self->ua->get($url)->result->json;
