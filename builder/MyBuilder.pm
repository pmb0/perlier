package builder::MyBuilder;
use v5.36;
use parent 'Module::Build';

# perlier parses with tree-sitter-perl, shipped as generated C sources in
# grammar/: they are compiled into share/ before share/ is installed.
sub ACTION_code ($self) {
  my $lib = 'share/tree-sitter-perl.so';
  if (!$self->up_to_date([glob 'grammar/tree-sitter-perl/src/*.[ch]'], $lib)) {
    require Text::Treesitter::Language;
    mkdir 'share';
    Text::Treesitter::Language::build($lib, 'grammar/tree-sitter-perl');
    $self->add_to_cleanup($lib, glob 'grammar/tree-sitter-perl/src/*.o');
  }
  return $self->SUPER::ACTION_code;
}

1;
