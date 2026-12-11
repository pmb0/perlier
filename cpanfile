requires 'perl', '5.036';
requires 'Text::Treesitter', '0.13';
requires 'IPC::Run3';

on test => sub {
  requires 'Test2::V0';
  requires 'JSON::PP';
};
