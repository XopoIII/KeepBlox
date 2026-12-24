--!strict
--- The shapes shared by the schema builders, checker and write-time coercion.
export type Kind =
	"number"
	| "string"
	| "boolean"
	| "buffer"
	| "enum"
	| "record"
	| "array"
	| "map"
	| "set"
	| "flags"
	| "big"
	| "timed"
	| "derived"
	| "transient"
	| "datatype"
	| "optional"
	| "any"

export type Policy = "clamp" | "reject"

export type Node = {
	read kind: Kind,
	read default: any,
	read min: number?,
	read max: number?,
	read integer: boolean?,
	read maxLength: number?,
	read maxKeyLength: number?,
	read values: { [string]: boolean }?,
	read names: { string }?,
	read fields: { [string]: Node }?,
	read open: boolean?,
	read item: Node?,
	read maxItems: number?,
	read policy: Policy?,
	read compute: ((data: any) -> any)?,
	read ttl: number?,
	read dtype: string?,
	read precision: string?,
	read enumName: string?,
}

export type Options = { [string]: any }

-- Types only: a module must still return one value.
return {}
