--- Assert that the config option `label` holds a positive integer, and return it.
--- @param value any
--- @param label string
--- @return integer
return function(value, label)
	assert(type(value) == "number" and value >= 1 and value % 1 == 0, label .. " must be a positive integer")
	return value
end
