{ runCommand }:
runCommand "plymouth-theme-eclipse" {} ''
  dir="$out/share/plymouth/themes/eclipse"
  mkdir -p "$dir"
  cp ${./eclipse}/*.png "$dir/"
  substitute ${./eclipse/eclipse.plymouth} "$dir/eclipse.plymouth" \
    --replace-fail "/usr/share/plymouth/themes/eclipse" "$dir"
''
