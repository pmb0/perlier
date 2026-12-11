#: Ternaries
#: A conditional that does not fit breaks before `?` and `:`.
my $status = $response->is_success ? 'ok' : $response->code == 429 ? 'rate_limited' : 'internal_error';
