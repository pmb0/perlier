#: A callback stays on the call's line
$app->hook(before_dispatch => sub ($c) { my $user = $c->current_user; $c->stash(user => $user); $c->app->log->debug("user " . $user->id) });
