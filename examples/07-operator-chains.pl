#: Long boolean and // chains break after each operator
return 1 if $user->is_admin
  || $post->author_id == $user->id && !$post->is_locked
  || $user->has_role('moderator');
