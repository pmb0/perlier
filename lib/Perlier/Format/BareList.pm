package Perlier::Format::BareList;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

# Lists without delimiters after a head (`die LIST`, `use Module LIST`,
# `return LIST`) and stages (`map {...} LIST`): the first item beside the
# head, no trailing comma. A role of Perlier::Formatter: its methods are
# the formatter's.

use Perlier::Doc qw(:all);
use Perlier::Format::Node qw(kids inside);
use Perlier::Format::Call qw(%SHORT is_stage);
use Perlier::Format::List qw(huggable_item hugs_last block_like_braces);

my %PRINTER;

# A list without delimiters after its head (`die`, `use Module`, `map
# {...}`): head and items on one line if they fit, else one item per line,
# the first beside the head (a head alone on its line reads like a
# statement of its own), without a trailing comma: there is no closing
# delimiter. A single item breaks itself.
sub bare_list_doc($self, $head, $nodes, %opt) {
  my $l = $self->list_items(@$nodes);
  my @items = @{$l->{items}};
  die { unformattable => 'comment after a list without parentheses' }
    if @{$l->{dangling}};
  return $head if !@items;
  my @docs = map { $self->item_doc($_) } @items;
  return $self->_commented_bare_list($head, \@items, \@docs)
    if grep { @{$_->{leading}} || @{$_->{trailing}} } @items;
  my $broken = sub (%opt) {
    my ($first, @rest) = @docs;
    return [$head, ' ', $first] if !@rest;
    my $beside = group(
      [
        $head,
        ' ',
        $first,
        ',',
        indent([line(), join_docs([',', line()], @rest)]),
      ],
      %opt,
    );
    return $beside
      if $SHORT{$items[0]{parts}[0]->type} || @{$items[0]{parts}} > 1;
    my $below = group(
      [$head, indent([line(), join_docs([',', line()], @docs)])],
      break => !!1,
    );
    # A first item that would break leaves the rest hanging below its
    # closing line: then all items go below the head
    return $below if will_break($first);
    my $first_beside = [
      $head,
      ' ',
      flat_doc($first),
      group(
        [',', indent([line(), join_docs([',', line()], @rest)])],
        break => !!1,
      ),
    ];
    # A later item that must break rules out all on one line, as when it
    # breaks for its length
    return best_fitting(
      flat => [$head, ' ', join_docs(', ', @docs)],
      variants => [$first_beside],
      expanded => $below,
    );
  };
  # map {...} LIST with a block that breaks: the flat alternatives below
  # would measure only up to its first line break, so the list goes on its
  # closing line and breaks there on its own
  return _after_closing_line($head, @docs) if will_break($head);
  if (_leads_with_block(@items)) {
    # dies {...}, qr//: the block stays with its call; the rest goes below
    # it, unless the block itself does not fit
    my ($first, @rest) = @docs;
    # is_deeply { X->env }, {...}: the last argument expands as usual
    my @init = @rest[0 .. $#rest - 1];
    my @hug_last =
      huggable_item($items[-1]) &&
        !$self->breaks_before_hug([@items[1 .. $#items]], \@rest)
        ? [
          $head,
          ' ',
          flat_doc($first),
          (map { (', ', $_) } @init),
          ', ',
          group($self->item_doc($items[-1], !!1), break => !!1),
        ]
        : ();
    return best_fitting(
      flat => [$head, ' ', join_docs(', ', @docs)],
      variants => [
        @hug_last,
        [
          $head,
          ' ',
          flat_doc($first),
          group(
            [
              ',',
              $opt{in_list}
                ? [line(), join_docs([',', line()], @rest)]
                : indent([line(), join_docs([',', line()], @rest)]),
            ],
            break => !!1,
          ),
        ],
      ],
      expanded => [
        $head,
        ' ',
        group($self->item_doc($items[0], !!1), break => !!1),
        map { (', ', $_) } @rest,
      ],
    );
  }
  if (_hugs_first(@items)) {
    my @tail = map { (', ', $_) } @docs[1 .. $#docs];
    return best_fitting(
      flat => [$head, ' ', $docs[0], @tail],
      variants => [
        [
          $head,
          ' ',
          group($self->item_doc($items[0], !!1), break => !!1),
          @tail,
        ],
      ],
      expanded => $broken->(break => !!1),
    );
  }
  return $broken->() if !hugs_last(@items);
  return $broken->() if $self->breaks_before_hug(\@items, \@docs);
  my @init = map { ($_, ', ') } @docs[0 .. $#docs - 1];
  return best_fitting(
    flat => [$head, ' ', @init, $docs[-1]],
    variants => [
      [
        $head,
        ' ',
        @init,
        group($self->item_doc($items[-1], !!1), break => !!1),
      ],
    ],
    expanded => $broken->(break => !!1),
  );
}

# The grammar reads `like dies {...}, qr//` as dies({...}, qr//), but qr//
# is like's: dies {...} is one argument there, which Prettier would not hug
sub _leads_with_block(@items) {
  my $first = $items[0]{parts}[0];
  return (
    @items > 1 &&
    @{$items[0]{parts}} == 1 &&
    $first->type eq 'anonymous_hash_expression' &&
    block_like_braces([inside($first, '{', '}')])
  );
}

# bless {...}, $class: the first item expands, the short rest follows its
# closing brace, like Prettier's setTimeout(function () {...}, 500)
sub _hugs_first(@items) {
  return (
    @items > 1 &&
    @{$items[0]{parts}} == 1 &&
    huggable_item($items[0]) &&
    !grep { @{$_->{parts}} > 1 || !$SHORT{$_->{parts}[0]->type} } @items[1 ..
      $#items]
  );
}

# A stage's head (keyword and block or object) and the list it applies to.
sub _stage($self, $n) {
  my ($kw, $object, @rest) = kids($n);
  # `stderr_of {...}`, `print {$fh}`: the grammar reads the braces after a
  # name as an indirect object, which holds statements in the first
  my $doc =
    $object->type eq 'block' ||
      grep({ $_->type =~ /_statement$/ } kids($object))
      ? $self->block($object, 'flat_keep')
      : $self->generic($object);
  return ([$self->generic_or_text($kw), ' ', $doc], \@rest);
}

# Stages applied to one another (sum0 map {...} grep {...} @x) read like a
# call chain and break like one: one stage per line.
sub stages($self, $n) {
  my ($head, $rest) = $self->_stage($n);
  my @heads = ($head);
  while (@$rest == 1 && is_stage($rest->[0])) {
    (my $h, $rest) = $self->_stage($rest->[0]);
    push @heads, $h;
  }
  if (@heads == 1) {
    return $self->bare_list_doc($head, $rest) if will_break($head);
    # map {...} LIST that does not fit: the list below its block, one item
    # per line, like the list of a chain of stages
    my $l = $self->list_items(@$rest);
    return $self->bare_list_doc($head, $rest)
      if @{$l->{items}} < 2 ||
        @{$l->{dangling}} ||
        grep { @{$_->{leading}} || @{$_->{trailing}} } @{$l->{items}};
    my @docs = map { $self->item_doc($_) } @{$l->{items}};
    my $one_line = [$head, ' ', join_docs(', ', @docs)];
    return best_fitting(
      flat => $one_line,
      variants => [
        # Only the last item breaks: it starts on the line, as a hugged one
        (will_break($docs[-1]) && !will_break([@docs[0 .. $#docs - 1]])
          ? $one_line
          : ()),
        group(
          [flat_doc($head), indent([line(), join_docs([',', line()], @docs)])],
          break => !!1,
        ),
      ],
      # When the block itself must break, as if it were written broken
      expanded => _after_closing_line($head, @docs),
    );
  }
  # The list the chain starts from goes on a line of its own, too
  my $l = $self->list_items(@$rest);
  die { unformattable => 'comment in a list without parentheses' }
    if @{$l->{dangling}} ||
      grep { @{$_->{leading}} || @{$_->{trailing}} } @{$l->{items}};
  my @docs = map { $self->item_doc($_) } @{$l->{items}};
  push @heads, group(join_docs([',', line()], @docs)) if @docs;
  my ($first, @more) = @heads;
  return group([$first, indent([map { (line(), $_) } @more])]);
}

# Comments among the items: one item per line, the first beside the head
# unless a comment comes before it, as in a list in parentheses
sub _commented_bare_list($self, $head, $items, $docs) {
  my @body;
  for my $i (0 .. $#$items) {
    my $item = $items->[$i];
    push @body, hardline() if $i;
    push @body, softline() if $i && $item->{blank};
    push @body, map { [$_, hardline()] } @{$item->{leading}};
    push @body, $docs->[$i], $i < $#$items ? ',' : '';
    push @body,
      map { (line_suffix(" $_"), break_parent()) } @{$item->{trailing}};
  }
  my $beside = !@{$items->[0]{leading}};
  return [
    $head,
    $beside ? (' ', shift(@body), shift(@body)) : (),
    indent([$beside ? () : hardline(), @body]),
    break_parent(),
  ];
}

# HEAD {\n...\n} LIST: the list follows the block's closing line, and breaks
# there on its own
sub _after_closing_line($head, $first, @rest) {
  return [
    $head,
    ' ',
    group([
      $first,
      @rest ? (',', indent([line(), join_docs([',', line()], @rest)])) : (),
    ]),
  ];
}

$PRINTER{map_grep_expression} = sub ($self, $n) {
  return $self->generic($n) if !is_stage($n);
  return $self->stages($n);
};
$PRINTER{sort_expression} = $PRINTER{map_grep_expression};

# This module's rules, by node type, for Perlier::Formatter's dispatch
sub printers() {
  return %PRINTER;
}

1;
