#: Chained ternaries indent each level, as in Prettier
my $label = $stock==0 ? 'sold out' : $stock<5 ? 'only a few left'
    : $stock<50 ? 'in stock' : 'plenty';
