#: Blocks are always broken, long conditions break inside the parentheses
if($order->is_paid){$order->ship}
elsif ($order->is_pending && $order->created_at < $yesterday
       && !$order->customer->is_vip)
{
    $order->cancel;
}
else { return }
