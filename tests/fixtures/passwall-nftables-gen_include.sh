gen_include() {
	local nft_chain_file=$TMP_PATH/PSW_RULE.nft
	local tmp_file="${nft_chain_file}.$$"
	nft list table $NFTABLE_NAME > "$tmp_file" && mv -f "$tmp_file" "$nft_chain_file" || {
		rm -f "$tmp_file"
		return 1
	}
	flush_include

	local __nft=" "
	__nft=$(cat <<- EOF

		if ! nft list chain $NFTABLE_NAME mangle_prerouting | grep -q PSW_DIVERT; then
			nft -f "${nft_chain_file}" || return 1
		fi

		${MY_PATH} update_lan_sets
		${MY_PATH} update_wan_sets
	EOF
	)

	cat <<-EOF >> $FWI
	${__nft}

	return 0
	EOF
	return 0
}
