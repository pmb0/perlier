#: Nested calls break from the outside in, with trailing commas
my $mail = Email::Simple->create(header => [To => $user->email, From => 'shop@example.com', Subject => "Order $order_id"], body => $text);
