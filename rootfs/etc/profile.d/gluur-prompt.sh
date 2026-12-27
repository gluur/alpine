# The prompt: the name of the device, black on the yellow of Gluur, then the folder.
# Read by /etc/profile at login. A terminal without colour keeps the plain one.
case "${TERM:-dumb}" in
dumb | vt*) ;;
*256color* | *kitty* | *ghostty* | alacritty*) PS1='\[\e[1;38;5;16;48;5;220m\] \h \[\e[0m\] \w \$ ' ;;
*) PS1='\[\e[30;43m\] \h \[\e[0m\] \w \$ ' ;;
esac
