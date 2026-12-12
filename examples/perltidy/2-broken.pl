if ($user->is_active) {
    notify($user, "Welcome");
}
my $order = $shop->order(
    user  => $user,
    items => \@items,
);
