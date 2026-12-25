# Compares two I2C traces, upstream's first. They have to be the same line by
# line, except for display data whose position lies in one of the two logos.
# Then the logos of the second trace are written to the file "logos".
# hw is the board type; prints the number of transfers that differ.

function value(hex) { return index("0123456789abcdef", substr(hex, 1, 1)) * 16 + index("0123456789abcdef", substr(hex, 2, 1)) - 17 }

function box(x, page) { # 1: large logo, 2: small logo, 0: elsewhere
	if (hw == "pcie") { x -= 32; page -= 8 }
	if (page != 0 && page != 1) return 0
	column = x
	row = page
	if (x >= 21 && x <= 75) return 1
	if (x >= 1 && x <= 16) return 2
	return 0
}

function draw(which, first, last,    x, y, bits, line, any, text) {
	for (y = 0; y < 16; y++) {
		line = ""
		for (x = first; x <= last; x++) {
			bits = cell[x, int(y / 8)]
			line = line (int(bits / 2 ^ (y % 8)) % 2 ? "#" : ".")
		}
		if (line ~ /#/) any = 1
		text = text line "\n"
	}
	if (any) { drawn[which] = 1; printf "%s\n", text > logos }
}

NR == FNR { want[FNR] = $0; lines = FNR; next }

{
	place = 0
	if ($3 == "00" && $4 != "") {
		v = value($4)
		if (v >= 176 && v < 192) page = v - 176
		else if (v >= 16 && v < 32) x = (v - 16) * 16 + x % 16
		else if (v < 16) x = int(x / 16) * 16 + v
	} else if ($3 == "40") {
		place = box(x, page)
		x++
	}
	if ($0 != want[FNR]) {
		if (!place || substr($0, 1, 7) != substr(want[FNR], 1, 7)) {
			printf "line %d: \"%s\", upstream \"%s\"\n", FNR, $0, want[FNR] > "/dev/stderr"
			bad = 1
			exit 1
		}
		count++
		ours[place] = 1 # other texts are drawn at the same position
	}
	if (place) {
		cell[column, row] = value($4)
		if (row == 1 && column == 75 && ours[1] && !drawn[1]) draw(1, 21, 75)
		if (row == 1 && column == 16 && ours[2] && !drawn[2]) draw(2, 1, 16)
	}
}

END {
	if (bad) exit 1
	if (FNR != lines) { print "different number of transfers" > "/dev/stderr"; exit 1 }
	print count + 0
}
